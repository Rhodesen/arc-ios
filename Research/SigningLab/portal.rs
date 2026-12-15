use super::*;
use crate::anisette::{
    AnisetteClientInfo, AnisetteDataGenerator, AnisetteDataResponse, AnisetteProvider,
    CachedAnisettePayload,
};
use crate::dev::device_type::DeveloperDeviceType::Any;
use base64::prelude::*;
use plist::{Dictionary, Value};
use sha2::{Digest, Sha256};
use std::sync::{
    OnceLock,
    atomic::{AtomicU64, Ordering},
};
use std::time::Instant;
use tokio::sync::{Mutex as AsyncMutex, RwLock};
use tokio_util::sync::CancellationToken;

const ANISETTE_CACHE_TTL: Duration = Duration::from_secs(25);
const SESSION_CACHE_TTL: Duration = Duration::from_secs(600);

const ALLOWED_UPDATE_FEATURES: &[&str] = &[
    "APG3427HIY",
    "IAD53UNK2F",
    "push",
    "associatedDomains",
    "dataProtection",
    "gameCenter",
    "inAppPurchase",
    "siri",
    "applePay",
    "vpn",
    "networkExtensions",
    "multipath",
    "hotspot",
    "nfc",
    "classKit",
    "autoFillCredentialProvider",
    "accessWiFiInformation",
    "wirelessAccessoryConfiguration",
];

#[derive(Deserialize)]
struct Request {
    saved: Saved,
    op: String,
    team: String,
    params: String,
    confirmed: bool,
}

#[derive(Clone, PartialEq, Eq)]
struct SessionKey {
    origin: String,
    adsid: String,
    token_hash: [u8; 32],
    record_id: Option<[u8; 16]>,
}

impl SessionKey {
    fn from_saved(s: &Saved) -> Self {
        let mut h = Sha256::new();
        h.update(s.token.as_bytes());
        Self {
            origin: s.origin.clone(),
            adsid: s.adsid.clone(),
            token_hash: h.finalize().into(),
            record_id: s.record.identifier,
        }
    }
}

struct CachedAnisette {
    fetched_at: Instant,
    payload: CachedAnisettePayload,
}

struct CachedMacProvider {
    inner: MacProvider,
    cache: AsyncMutex<Option<CachedAnisette>>,
    anisette_calls: Arc<AtomicU64>,
    cache_hits: Arc<AtomicU64>,
}

impl CachedMacProvider {
    fn new(inner: MacProvider, anisette_calls: Arc<AtomicU64>, cache_hits: Arc<AtomicU64>) -> Self {
        Self {
            inner,
            cache: AsyncMutex::new(None),
            anisette_calls,
            cache_hits,
        }
    }
    async fn clear_cache(&self) {
        *self.cache.lock().await = None;
    }
}

impl crate::ApprovedProvider for CachedMacProvider {}

#[async_trait::async_trait]
impl AnisetteProvider for CachedMacProvider {
    async fn get_client_info(&self) -> Result<AnisetteClientInfo, Report> {
        self.inner.get_client_info().await
    }

    async fn get_anisette_data(&self) -> Result<AnisetteDataResponse, Report> {
        let mut guard = self.cache.lock().await;
        if let Some(entry) = guard.as_ref()
            && entry.fetched_at.elapsed() < ANISETTE_CACHE_TTL
        {
            self.cache_hits.fetch_add(1, Ordering::Relaxed);
            return Ok(AnisetteDataResponse::AnisetteData(entry.payload.clone()));
        }
        self.anisette_calls.fetch_add(1, Ordering::Relaxed);
        let fresh = self.inner.get_anisette_data().await?;
        match fresh {
            AnisetteDataResponse::AnisetteData(payload) => {
                *guard = Some(CachedAnisette {
                    fetched_at: Instant::now(),
                    payload: payload.clone(),
                });
                Ok(AnisetteDataResponse::AnisetteData(payload))
            }
            other => Ok(other),
        }
    }

    async fn provision(
        &mut self,
        gs: &Arc<crate::auth::grandslam::GrandSlam>,
        force: bool,
    ) -> Result<(), Report> {
        self.clear_cache().await;
        self.inner.provision(gs, force).await
    }

    fn reset_anisette_state(&self) -> Result<bool, Report> {
        self.inner.reset_anisette_state()
    }
}

struct CachedSession {
    key: SessionKey,
    created_at: Instant,
    gs: Arc<crate::auth::grandslam::GrandSlam>,
    provider: Arc<RwLock<CachedMacProvider>>,
    record: Arc<Mutex<Record>>,
    anisette_calls: Arc<AtomicU64>,
    cache_hits: Arc<AtomicU64>,
}

struct PortalRuntime {
    rt: tokio::runtime::Runtime,
    exec_lock: Mutex<()>,
    session: Mutex<Option<CachedSession>>,
    cancel: Mutex<Option<CancellationToken>>,
    apple_calls: AtomicU64,
}

impl PortalRuntime {
    fn global() -> Option<&'static Self> {
        static INSTANCE: OnceLock<Option<PortalRuntime>> = OnceLock::new();
        INSTANCE
            .get_or_init(|| {
                // Use current_thread runtime so tokio feature "rt" suffices and thread_local!
                // RESULT/CODE/PROVIDER stay bound to the calling thread.
                let rt = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .ok()?;
                Some(PortalRuntime {
                    rt,
                    exec_lock: Mutex::new(()),
                    session: Mutex::new(None),
                    cancel: Mutex::new(None),
                    apple_calls: AtomicU64::new(0),
                })
            })
            .as_ref()
    }

    fn invalidate(&self) {
        if let Ok(mut guard) = self.session.lock() {
            *guard = None;
        }
    }

    fn cancel_active(&self) {
        if let Ok(guard) = self.cancel.lock()
            && let Some(token) = guard.as_ref()
        {
            token.cancel();
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Stage {
    Policy,
    ProviderInfo,
    GrandSlam,
    Anisette,
    AppleRequest,
    Parse,
    Timeout,
    Cancelled,
}

impl Stage {
    fn as_str(self) -> &'static str {
        match self {
            Stage::Policy => "policy",
            Stage::ProviderInfo => "provider_info",
            Stage::GrandSlam => "grandslam",
            Stage::Anisette => "anisette",
            Stage::AppleRequest => "apple",
            Stage::Parse => "parse",
            Stage::Timeout => "timeout",
            Stage::Cancelled => "cancelled",
        }
    }
}

struct PortalFailure {
    stage: Stage,
    code: i64,
}

fn valid_string(v: Option<&Value>, max_len: usize) -> bool {
    matches!(v, Some(Value::String(s)) if !s.is_empty() && s.len() <= max_len)
}

fn route(op: &str, confirmed: bool, args: &Dictionary) -> Result<(String, bool), Report> {
    let (method, write): (&str, bool) = match op {
        "teams" => ("listTeams", false),
        "certs" => ("listAllDevelopmentCerts", false),
        "issue" => ("submitDevelopmentCSR", true),
        "ids" => ("listAppIds", false),
        "register" => ("addAppId", true),
        "updateId" => ("updateAppId", true),
        "devices" => ("listDevices", false),
        "enroll" => ("addDevice", true),
        "profiles" => ("listProvisioningProfiles", false),
        "download" => ("downloadProvisioningProfile", false),
        "profile" => ("downloadTeamProvisioningProfile", true),
        "groups" => ("listApplicationGroups", false),
        "addGroup" => ("addApplicationGroup", true),
        "assignGroup" => ("assignApplicationGroupToAppId", true),
        _ => bail!("not supported"),
    };
    if write != confirmed {
        bail!("consent mismatch")
    }
    let valid = match op {
        "teams" | "certs" | "ids" | "devices" | "groups" => args.is_empty(),
        "issue" => {
            args.len() == 3
                && valid_string(args.get("csrContent"), 8192)
                && valid_string(args.get("machineId"), 128)
                && valid_string(args.get("machineName"), 128)
        }
        "register" | "addGroup" => {
            args.len() == 2
                && valid_string(args.get("identifier"), 255)
                && valid_string(args.get("name"), 255)
        }
        "enroll" => {
            args.len() == 2
                && valid_string(args.get("deviceNumber"), 64)
                && valid_string(args.get("name"), 128)
        }
        "profiles" => {
            args.len() == 1 && matches!(args.get("includeTeamProfiles"), Some(Value::Boolean(true)))
        }
        "download" => args.len() == 1 && valid_string(args.get("provisioningProfileId"), 128),
        "profile" => args.len() == 1 && valid_string(args.get("appIdId"), 128),
        "assignGroup" => {
            args.len() == 2
                && valid_string(args.get("appIdId"), 128)
                && match args.get("applicationGroups") {
                    Some(Value::String(s)) => !s.is_empty() && s.len() <= 128,
                    Some(Value::Array(items)) => {
                        !items.is_empty()
                            && items.len() <= 32
                            && items.iter().all(|v| valid_string(Some(v), 128))
                    }
                    _ => false,
                }
        }
        "updateId" => {
            args.len() >= 2
                && args.len() <= 24
                && valid_string(args.get("appIdId"), 128)
                && args.iter().all(|(k, v)| {
                    k == "appIdId"
                        || (ALLOWED_UPDATE_FEATURES.contains(&k.as_str())
                            && matches!(v, Value::Boolean(_)))
                })
        }
        _ => false,
    };
    if !valid {
        bail!("invalid parameters")
    }
    Ok((dev_url(method, if op == "teams" { Any } else { Ios }), write))
}

fn current_error_code() -> i64 {
    let r = RESULT.get();
    if r != 0 && r != 200 {
        r
    } else {
        CODE.get()
    }
}

async fn get_or_build_session(
    rt: &PortalRuntime,
    saved: &Saved,
    readonly: bool,
) -> Result<(Arc<crate::auth::grandslam::GrandSlam>, Arc<RwLock<CachedMacProvider>>, Arc<Mutex<Record>>, Arc<AtomicU64>, Arc<AtomicU64>), PortalFailure> {
    let key = SessionKey::from_saved(saved);
    if let Ok(guard) = rt.session.lock()
        && let Some(cached) = guard.as_ref()
        && cached.key == key
        && cached.created_at.elapsed() < SESSION_CACHE_TTL
    {
        return Ok((
            cached.gs.clone(),
            cached.provider.clone(),
            cached.record.clone(),
            cached.anisette_calls.clone(),
            cached.cache_hits.clone(),
        ));
    }

    let client = crate::policy::client().map_err(|_| PortalFailure {
        stage: Stage::Policy,
        code: 0,
    })?;
    let info = match crate::provider::info(&client, &saved.origin).await {
        Ok(v) => v,
        Err(_) if readonly && CODE.get() == 503 => {
            tokio::time::sleep(Duration::from_secs(2)).await;
            CODE.set(0);
            crate::provider::info(&client, &saved.origin)
                .await
                .map_err(|_| PortalFailure {
                    stage: Stage::ProviderInfo,
                    code: current_error_code(),
                })?
        }
        Err(_) => {
            return Err(PortalFailure {
                stage: Stage::ProviderInfo,
                code: current_error_code(),
            });
        }
    };
    let gs = Arc::new(
        crate::auth::grandslam::GrandSlam::new(info.clone(), false, None)
            .await
            .map_err(|_| PortalFailure {
                stage: Stage::GrandSlam,
                code: current_error_code(),
            })?,
    );
    let record = Arc::new(Mutex::new(saved.record.clone()));
    let anisette_calls = Arc::new(AtomicU64::new(0));
    let cache_hits = Arc::new(AtomicU64::new(0));
    let provider = Arc::new(RwLock::new(CachedMacProvider::new(
        MacProvider {
            url: saved.origin.clone(),
            client,
            info,
            record: record.clone(),
        },
        anisette_calls.clone(),
        cache_hits.clone(),
    )));
    if let Ok(mut guard) = rt.session.lock() {
        *guard = Some(CachedSession {
            key,
            created_at: Instant::now(),
            gs: gs.clone(),
            provider: provider.clone(),
            record: record.clone(),
            anisette_calls: anisette_calls.clone(),
            cache_hits: cache_hits.clone(),
        });
    }
    Ok((gs, provider, record, anisette_calls, cache_hits))
}

async fn execute(rt: &PortalRuntime, req: Request) -> Result<serde_json::Value, PortalFailure> {
    let raw_params = BASE64_STANDARD
        .decode(req.params)
        .map_err(|_| PortalFailure {
            stage: Stage::Parse,
            code: 0,
        })?;
    let mut params: Dictionary = plist::from_bytes(&raw_params).map_err(|_| PortalFailure {
        stage: Stage::Parse,
        code: 0,
    })?;
    let (url, write) = route(&req.op, req.confirmed, &params).map_err(|_| PortalFailure {
        stage: Stage::Policy,
        code: 0,
    })?;
    if req.op != "teams" {
        if req.team.is_empty() {
            return Err(PortalFailure {
                stage: Stage::Policy,
                code: 0,
            });
        }
        params.insert("teamId".into(), req.team.into());
    }
    let s = req.saved;
    if s.token.is_empty()
        || s.adsid.is_empty()
        || s.record.identifier.is_none()
        || s.record.adi_pb.as_ref().is_none_or(Vec::is_empty)
    {
        return Err(PortalFailure {
            stage: Stage::Policy,
            code: 0,
        });
    }

    let (gs, provider, record, anisette_calls, cache_hits) =
        get_or_build_session(rt, &s, !write).await?;
    let mut session = DeveloperSession::new(
        AppToken {
            token: s.token,
            duration: 0,
            expiry: 0,
        },
        s.adsid,
        gs,
        AnisetteDataGenerator::new(provider.clone()),
    );
    rt.apple_calls.fetch_add(1, Ordering::Relaxed);
    RESULT.set(0);
    provider_end();
    let dict = match session.send_dev_request_internal(&url, params).await {
        Ok(d) => d,
        Err(_) => {
            let code = current_error_code();
            let stage = if PROVIDER.get() {
                Stage::Anisette
            } else {
                Stage::AppleRequest
            };
            if matches!(code, 401 | -80046) || stage == Stage::Anisette {
                provider.read().await.clear_cache().await;
            }
            if matches!(code, 401 | -80046) {
                rt.invalidate();
            }
            return Err(PortalFailure { stage, code });
        }
    };
    let mut buf = Vec::new();
    plist::to_writer_binary(&mut buf, &dict).map_err(|_| PortalFailure {
        stage: Stage::Parse,
        code: 0,
    })?;
    let updated_record = record.lock().unwrap().clone();
    Ok(serde_json::json!({
        "result": BASE64_STANDARD.encode(buf),
        "record": updated_record,
        "metrics": {
            "anisette_calls": anisette_calls.load(Ordering::Relaxed),
            "anisette_cache_hits": cache_hits.load(Ordering::Relaxed),
            "apple_calls": rt.apple_calls.load(Ordering::Relaxed),
        }
    }))
}

thread_local! {pub static RESULT:Cell<i64>=const{Cell::new(0)};}

#[unsafe(no_mangle)]
pub extern "C" fn arca_portal_cancel() {
    if let Some(rt) = PortalRuntime::global() {
        rt.cancel_active();
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn arca_portal_invalidate() {
    if let Some(rt) = PortalRuntime::global() {
        rt.invalidate();
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_portal(ptr: *const c_char) -> *mut c_char {
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::panic::catch_unwind(|| {
        RESULT.set(0);
        provider_end();
        let input = unsafe { CStr::from_ptr(ptr) }.to_bytes();
        let req: Request = serde_json::from_slice(input).ok()?;
        let readonly = !req.confirmed;
        let rt = PortalRuntime::global()?;
        let _exec = rt.exec_lock.lock().ok()?;
        let token = CancellationToken::new();
        {
            let mut guard = rt.cancel.lock().ok()?;
            *guard = Some(token.clone());
        }
        struct ClearCancel<'a>(&'a PortalRuntime);
        impl Drop for ClearCancel<'_> {
            fn drop(&mut self) {
                if let Ok(mut g) = self.0.cancel.lock() {
                    *g = None;
                }
            }
        }
        let _clear = ClearCancel(rt);
        let result = rt.rt.block_on(async {
            tokio::select! {
                biased;
                _ = token.cancelled() => Err(PortalFailure { stage: Stage::Cancelled, code: 0 }),
                out = tokio::time::timeout(Duration::from_secs(60), execute(rt, req)) => match out {
                    Ok(res) => res,
                    Err(_) => Err(PortalFailure { stage: Stage::Timeout, code: 0 }),
                }
            }
        });
        let json = match result {
            Ok(v) => v,
            Err(f) => serde_json::json!({
                "error": f.code,
                "stage": f.stage.as_str(),
                "readonly": readonly,
            }),
        };
        Some(CString::new(json.to_string()).ok()?.into_raw())
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

#[cfg(test)]
mod portal_tests {
    use super::*;

    #[test]
    fn consent_and_no_revocation() {
        let mut d = Dictionary::new();
        for op in [
            "revoke",
            "delete",
            "deleteAppId",
            "issue",
            "register",
            "enroll",
            "profile",
            "addGroup",
            "assignGroup",
            "updateId",
        ] {
            assert!(route(op, false, &d).is_err());
        }
        assert!(route("revoke", true, &d).is_err());
        assert!(route("delete", true, &d).is_err());
        for (op, fields) in [
            ("issue", vec!["machineId", "machineName", "csrContent"]),
            ("register", vec!["name", "identifier"]),
            ("enroll", vec!["deviceNumber", "name"]),
            ("profile", vec!["appIdId"]),
            ("addGroup", vec!["name", "identifier"]),
            ("assignGroup", vec!["appIdId", "applicationGroups"]),
        ] {
            d.clear();
            for key in fields {
                d.insert(key.into(), "fixture".into());
            }
            assert!(route(op, false, &d).is_err());
            let (url, write) = route(op, true, &d).unwrap();
            assert!(write && url.starts_with("https://developerservices2.apple.com/"));
            d.insert("privateKey".into(), "fixture".into());
            assert!(route(op, true, &d).is_err());
        }
        // assignGroup also accepts array of group IDs (preserving distinct App Groups)
        d.clear();
        d.insert("appIdId".into(), "APP1".into());
        d.insert(
            "applicationGroups".into(),
            Value::Array(vec!["G1".into(), "G2".into()]),
        );
        assert!(route("assignGroup", true, &d).is_ok());

        // updateId allows only allowlisted boolean feature keys
        d.clear();
        d.insert("appIdId".into(), "APP1".into());
        d.insert("APG3427HIY".into(), true.into());
        assert!(route("updateId", false, &d).is_err());
        assert!(route("updateId", true, &d).is_ok());
        d.insert("com.apple.private.forbidden".into(), true.into());
        assert!(route("updateId", true, &d).is_err());

        // groups read-only route rejects confirmed=true
        d.clear();
        assert!(route("groups", false, &d).is_ok());
        assert!(route("groups", true, &d).is_err());
    }

    #[test]
    fn session_key_isolates_accounts_and_origins() {
        let base = Saved {
            origin: "https://ani.example.org".into(),
            record: Record {
                identifier: Some([1; 16]),
                adi_pb: Some(vec![2]),
            },
            token: "tokA".into(),
            adsid: "adsidA".into(),
        };
        let mut diff_origin = Saved {
            origin: "https://other.example.org".into(),
            record: base.record.clone(),
            token: base.token.clone(),
            adsid: base.adsid.clone(),
        };
        let diff_token = Saved {
            origin: base.origin.clone(),
            record: base.record.clone(),
            token: "tokB".into(),
            adsid: base.adsid.clone(),
        };
        let diff_account = Saved {
            origin: base.origin.clone(),
            record: base.record.clone(),
            token: base.token.clone(),
            adsid: "adsidB".into(),
        };
        assert_eq!(SessionKey::from_saved(&base), SessionKey::from_saved(&base));
        assert_ne!(SessionKey::from_saved(&base), SessionKey::from_saved(&diff_origin));
        assert_ne!(SessionKey::from_saved(&base), SessionKey::from_saved(&diff_token));
        assert_ne!(SessionKey::from_saved(&base), SessionKey::from_saved(&diff_account));
        diff_origin.origin = base.origin.clone();
        assert_eq!(SessionKey::from_saved(&base), SessionKey::from_saved(&diff_origin));
    }

    #[test]
    fn error_code_does_not_leak_http_200() {
        RESULT.set(200);
        CODE.set(0);
        assert_eq!(current_error_code(), 0);
        RESULT.set(37);
        assert_eq!(current_error_code(), 37);
        RESULT.set(0);
        CODE.set(503);
        assert_eq!(current_error_code(), 503);
        CODE.set(0);
    }
}
