use super::*;
use crate::anisette::{
    AnisetteClientInfo, AnisetteData, AnisetteDataGenerator, AnisetteDataResponse, AnisetteProvider,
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
    data: AnisetteData,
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
            return Ok(AnisetteDataResponse::Data(entry.data.clone()));
        }
        self.anisette_calls.fetch_add(1, Ordering::Relaxed);
        let fresh = self.inner.get_anisette_data().await?;
        match fresh {
            AnisetteDataResponse::Data(data) => {
                *guard = Some(CachedAnisette {
                    fetched_at: Instant::now(),
                    data: data.clone(),
                });
                Ok(AnisetteDataResponse::Data(data))
            }
            other => Ok(other),
        }
    }

    async fn resync(&self, sim: &str) -> Result<AnisetteDataResponse, Report> {
        self.clear_cache().await;
        self.anisette_calls.fetch_add(1, Ordering::Relaxed);
        let fresh = self.inner.resync(sim).await?;
        if let AnisetteDataResponse::Data(ref data) = fresh {
            *self.cache.lock().await = Some(CachedAnisette {
                fetched_at: Instant::now(),
                data: data.clone(),
            });
        }
        Ok(fresh)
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
    meta: Option<DevErrorMeta>,
}

#[derive(Clone, Default)]
pub(crate) struct DevErrorMeta {
    pub(crate) code: i64,
    pub(crate) http_code: Option<i64>,
    pub(crate) result_string: Option<String>,
    pub(crate) user_string: Option<String>,
    pub(crate) validation: Vec<String>,
}

fn looks_like_hex_token(s: &str) -> bool {
    let trimmed = s.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '-');
    let bytes = trimmed.as_bytes();
    let is_hex = |b: &u8| b.is_ascii_hexdigit();
    // Modern UDID (8-16 hex), Legacy UDID (40 hex), UUID (8-4-4-4-12), or long hex >= 20 chars
    if bytes.len() == 25 && bytes[8] == b'-' && bytes[..8].iter().all(is_hex) && bytes[9..].iter().all(is_hex) {
        return true;
    }
    if bytes.len() == 36
        && bytes[8] == b'-'
        && bytes[13] == b'-'
        && bytes[18] == b'-'
        && bytes[23] == b'-'
        && bytes.iter().enumerate().all(|(i, b)| matches!(i, 8 | 13 | 18 | 23) || is_hex(b))
    {
        return true;
    }
    bytes.len() >= 20 && bytes.iter().all(is_hex)
}

pub(crate) fn sanitize_apple_text(raw: &str) -> Option<String> {
    let mut tokens = Vec::new();
    for word in raw.split_whitespace() {
        if word.contains('@')
            || word.contains("://")
            || word.starts_with('/')
            || looks_like_hex_token(word)
            || word.len() >= 48
        {
            tokens.push("[redacted]");
        } else {
            tokens.push(word);
        }
    }
    let joined = tokens.join(" ");
    let cleaned: String = joined
        .chars()
        .filter(|c| !c.is_control())
        .take(200)
        .collect();
    let final_s = cleaned.trim();
    if final_s.is_empty() {
        None
    } else {
        Some(final_s.to_string())
    }
}

pub(crate) fn record_dev_error(code: i64, dict: &Dictionary) {
    RESULT.set(code);
    record_apple_ec(code);
    let http_code = dict
        .get("httpCode")
        .and_then(|v| v.as_signed_integer().or_else(|| v.as_string().and_then(|s| s.parse().ok())));
    let result_string = dict
        .get("resultString")
        .and_then(Value::as_string)
        .and_then(sanitize_apple_text);
    let user_string = dict
        .get("userString")
        .and_then(Value::as_string)
        .and_then(sanitize_apple_text);
    let mut validation = Vec::new();
    if let Some(Value::Array(items)) = dict.get("validationMessages") {
        for item in items.iter().take(3) {
            if let Some(d) = item.as_dictionary()
                && let Some(msg) = d
                    .get("validationUserMessage")
                    .or_else(|| d.get("validationMessage"))
                    .and_then(Value::as_string)
                    .and_then(sanitize_apple_text)
            {
                validation.push(msg);
            }
        }
    }
    DEV_ERROR.with(|slot| {
        *slot.borrow_mut() = Some(DevErrorMeta {
            code,
            http_code,
            result_string,
            user_string,
            validation,
        });
    });
}

fn clear_dev_error() {
    RESULT.set(0);
    DEV_ERROR.with(|slot| {
        *slot.borrow_mut() = None;
    });
}

fn take_dev_error() -> Option<DevErrorMeta> {
    DEV_ERROR.with(|slot| slot.borrow_mut().take())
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
            (args.len() == 2
                || (args.len() == 3
                    && matches!(args.get("DTDK_Platform"), Some(Value::String(p)) if p == "ios")))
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
        meta: None,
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
                    meta: None,
                })?
        }
        Err(_) => {
            return Err(PortalFailure {
                stage: Stage::ProviderInfo,
                code: current_error_code(),
                meta: None,
            });
        }
    };
    let info = normalize_client_info(info);
    let gs = Arc::new(
        crate::auth::grandslam::GrandSlam::new(info.clone(), false, None)
            .await
            .map_err(|_| PortalFailure {
                stage: Stage::GrandSlam,
                code: current_error_code(),
                meta: None,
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
            meta: None,
        })?;
    let mut params: Dictionary = plist::from_bytes(&raw_params).map_err(|_| PortalFailure {
        stage: Stage::Parse,
        code: 0,
        meta: None,
    })?;
    let (url, write) = route(&req.op, req.confirmed, &params).map_err(|_| PortalFailure {
        stage: Stage::Policy,
        code: 0,
        meta: None,
    })?;
    if req.op != "teams" {
        if req.team.is_empty() {
            return Err(PortalFailure {
                stage: Stage::Policy,
                code: 0,
                meta: None,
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
            meta: None,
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
    clear_dev_error();
    provider_end();
    let dict = match session.send_dev_request_internal(&url, params).await {
        Ok(d) => d,
        Err(_) => {
            let code = current_error_code();
            let meta = take_dev_error();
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
            return Err(PortalFailure { stage, code, meta });
        }
    };
    let mut buf = Vec::new();
    plist::to_writer_binary(&mut buf, &dict).map_err(|_| PortalFailure {
        stage: Stage::Parse,
        code: 0,
        meta: None,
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

thread_local! {
    pub static RESULT: Cell<i64> = const { Cell::new(0) };
    static DEV_ERROR: std::cell::RefCell<Option<DevErrorMeta>> = const { std::cell::RefCell::new(None) };
    static AUTH_DIAG: std::cell::RefCell<AuthDiag> = const { std::cell::RefCell::new(AuthDiag::empty()) };
    static DIAG_ACTIVE: Cell<bool> = const { Cell::new(false) };
}

// Pinned isideload aa13fece (commit a0742ec2, Issue #35): ani.sidestore.io /v3/client_info
// still advertises macOS 10.12.6, which Apple GSA rejects for modern 2FA accounts (forcing
// SMS 2FA that fails with HTTP 403) and conflicts with GrandSlam's X-Xcode-Version 27.0.
// We still fetch & validate /v3/client_info from the approved origin first, then upgrade
// outdated Mac OS X 10.x identities to isideload's pinned modern macOS identity.
pub(crate) const MODERN_MAC_CLIENT_INFO: &str =
    "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
pub(crate) const MODERN_MAC_USER_AGENT: &str = "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0";

pub(crate) fn normalize_client_info(info: AnisetteClientInfo) -> AnisetteClientInfo {
    if info.client_info.contains("Mac OS X;10.") {
        mark_client_info_upgraded();
        AnisetteClientInfo {
            client_info: MODERN_MAC_CLIENT_INFO.to_string(),
            user_agent: MODERN_MAC_USER_AGENT.to_string(),
        }
    } else {
        info
    }
}

#[derive(Clone, Default)]
pub(crate) struct AuthDiag {
    pub(crate) substage: &'static str,
    pub(crate) http_code: i64,
    pub(crate) anisette_code: i64,
    pub(crate) apple_ec: i64,
    pub(crate) apple_hsc: i64,
    pub(crate) reason: &'static str,
    pub(crate) reprovisioned: bool,
    pub(crate) resynced: bool,
    pub(crate) client_info_upgraded: bool,
}

impl AuthDiag {
    const fn empty() -> Self {
        Self {
            substage: "",
            http_code: 0,
            anisette_code: 0,
            apple_ec: 0,
            apple_hsc: 0,
            reason: "",
            reprovisioned: false,
            resynced: false,
            client_info_upgraded: false,
        }
    }
}

pub(crate) fn clear_auth_diag() {
    AUTH_DIAG.with(|d| *d.borrow_mut() = AuthDiag::empty());
}

pub(crate) fn begin_auth_run() {
    clear_auth_diag();
    DIAG_ACTIVE.set(true);
}

pub(crate) fn end_auth_run() {
    DIAG_ACTIVE.set(false);
}

pub(crate) fn set_auth_substage(s: &'static str) {
    AUTH_DIAG.with(|d| d.borrow_mut().substage = s);
}

pub(crate) fn record_provider_http(code: i64) {
    AUTH_DIAG.with(|d| d.borrow_mut().http_code = code);
}

pub(crate) fn record_apple_http(code: i64) {
    AUTH_DIAG.with(|d| {
        let mut diag = d.borrow_mut();
        if (200..300).contains(&code) {
            diag.http_code = 0;
        } else {
            diag.http_code = code;
        }
    });
}

pub(crate) fn record_anisette_code(code: i64) {
    AUTH_DIAG.with(|d| d.borrow_mut().anisette_code = code);
}

pub(crate) fn record_apple_ec(code: i64) {
    if code != 0 {
        AUTH_DIAG.with(|d| d.borrow_mut().apple_ec = code);
    }
}

pub(crate) fn record_apple_hsc(code: i64) {
    if code != 0 {
        AUTH_DIAG.with(|d| d.borrow_mut().apple_hsc = code);
    }
}

pub(crate) fn record_auth_reason(reason: &'static str) {
    AUTH_DIAG.with(|d| d.borrow_mut().reason = reason);
}

pub(crate) fn mark_reprovisioned() {
    AUTH_DIAG.with(|d| d.borrow_mut().reprovisioned = true);
}

pub(crate) fn mark_resynced() {
    AUTH_DIAG.with(|d| d.borrow_mut().resynced = true);
}

pub(crate) fn mark_client_info_upgraded() {
    AUTH_DIAG.with(|d| d.borrow_mut().client_info_upgraded = true);
}

pub(crate) fn auth_diag_json() -> Option<serde_json::Value> {
    AUTH_DIAG.with(|d| {
        let diag = d.borrow();
        if diag.substage.is_empty()
            && diag.http_code == 0
            && diag.anisette_code == 0
            && diag.apple_ec == 0
            && diag.apple_hsc == 0
            && diag.reason.is_empty()
            && !diag.reprovisioned
            && !diag.resynced
            && !diag.client_info_upgraded
        {
            None
        } else {
            Some(serde_json::json!({
                "substage": diag.substage,
                "httpCode": diag.http_code,
                "anisetteCode": diag.anisette_code,
                "appleEc": diag.apple_ec,
                "appleHsc": diag.apple_hsc,
                "reason": diag.reason,
                "reprovisioned": diag.reprovisioned,
                "resynced": diag.resynced,
                "clientInfoUpgraded": diag.client_info_upgraded,
            }))
        }
    })
}

pub(crate) fn auth_diag_json_if_active() -> Option<serde_json::Value> {
    if DIAG_ACTIVE.get() {
        auth_diag_json()
    } else {
        None
    }
}

pub(crate) fn is_transient_provider_http() -> bool {
    let h = AUTH_DIAG.with(|d| d.borrow().http_code);
    matches!(h, 502 | 503 | 504) || CODE.get() == 503
}

async fn probe_anisette_async(origin_raw: &str) -> serde_json::Value {
    let Ok(origin) = crate::provider::origin(origin_raw) else {
        return serde_json::json!({
            "reachable": false,
            "platformOk": false,
            "httpCode": 0,
            "latencyMs": 0,
            "stage": "origin",
            "error": "需要单个合法的 HTTPS 服务地址"
        });
    };
    let Ok(client) = crate::policy::client() else {
        return serde_json::json!({
            "reachable": false,
            "platformOk": false,
            "httpCode": 0,
            "latencyMs": 0,
            "stage": "client_info",
            "error": "本地 HTTP/TLS 客户端初始化失败"
        });
    };
    let url = format!("{origin}/v3/client_info");
    let start = Instant::now();
    for attempt in 0..2 {
        match tokio::time::timeout(Duration::from_secs(15), client.get(&url).send()).await {
            Ok(Ok(resp)) => {
                let status = resp.status().as_u16() as i64;
                if matches!(status, 502 | 503 | 504) && attempt == 0 {
                    tokio::time::sleep(Duration::from_secs(2)).await;
                    continue;
                }
                let latency_ms = start.elapsed().as_millis() as u64;
                if status != 200 {
                    return serde_json::json!({
                        "reachable": true,
                        "platformOk": false,
                        "httpCode": status,
                        "latencyMs": latency_ms,
                        "stage": "client_info",
                        "error": format!("辅助服务返回 HTTP {status}")
                    });
                }
                match tokio::time::timeout(Duration::from_secs(10), resp.bytes()).await {
                    Ok(Ok(body)) if body.len() <= 131072 => {
                        match serde_json::from_slice::<AnisetteClientInfo>(&body) {
                            Ok(v) => {
                                let ok = v.client_info.contains("Mac")
                                    && [&v.client_info, &v.user_agent].iter().all(|s| {
                                        !s.is_empty()
                                            && s.len() <= 1024
                                            && s.bytes().all(|b| matches!(b, 32..=126))
                                    });
                                return serde_json::json!({
                                    "reachable": true,
                                    "platformOk": ok,
                                    "httpCode": 200,
                                    "latencyMs": latency_ms,
                                    "stage": "client_info",
                                    "error": if ok { "" } else { "元数据缺少有效 Mac 平台字段" }
                                });
                            }
                            Err(_) => {
                                return serde_json::json!({
                                    "reachable": true,
                                    "platformOk": false,
                                    "httpCode": 200,
                                    "latencyMs": latency_ms,
                                    "stage": "client_info",
                                    "error": "返回 JSON 格式无效"
                                });
                            }
                        }
                    }
                    _ => {
                        return serde_json::json!({
                            "reachable": true,
                            "platformOk": false,
                            "httpCode": 200,
                            "latencyMs": latency_ms,
                            "stage": "client_info",
                            "error": "读取响应体超时或超长"
                        });
                    }
                }
            }
            Ok(Err(e)) => {
                let latency_ms = start.elapsed().as_millis() as u64;
                let kind = if e.is_timeout() {
                    "连接或响应超时"
                } else if e.is_connect() {
                    "无法建立 TLS/TCP 连接（请检查网络、代理或证书）"
                } else {
                    "请求传输失败"
                };
                return serde_json::json!({
                    "reachable": false,
                    "platformOk": false,
                    "httpCode": 0,
                    "latencyMs": latency_ms,
                    "stage": "client_info",
                    "error": kind
                });
            }
            Err(_) => {
                if attempt == 0 {
                    continue;
                }
                return serde_json::json!({
                    "reachable": false,
                    "platformOk": false,
                    "httpCode": 0,
                    "latencyMs": start.elapsed().as_millis() as u64,
                    "stage": "timeout",
                    "error": "连接超时（15 秒）"
                });
            }
        }
    }
    serde_json::json!({
        "reachable": false,
        "platformOk": false,
        "httpCode": 0,
        "latencyMs": start.elapsed().as_millis() as u64,
        "stage": "client_info",
        "error": "辅助服务不可达"
    })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_probe_anisette(ptr: *const c_char) -> *mut c_char {
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    std::panic::catch_unwind(|| {
        let origin = unsafe { CStr::from_ptr(ptr) }.to_str().ok()?;
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()?;
        let out = rt.block_on(probe_anisette_async(origin));
        Some(CString::new(out.to_string()).ok()?.into_raw())
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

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
        clear_dev_error();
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
                _ = token.cancelled() => Err(PortalFailure { stage: Stage::Cancelled, code: 0, meta: None }),
                out = tokio::time::timeout(Duration::from_secs(60), execute(rt, req)) => match out {
                    Ok(res) => res,
                    Err(_) => Err(PortalFailure { stage: Stage::Timeout, code: 0, meta: None }),
                }
            }
        });
        let json = match result {
            Ok(v) => v,
            Err(f) => {
                let mut obj = serde_json::Map::new();
                obj.insert("error".into(), serde_json::json!(f.code));
                obj.insert("stage".into(), serde_json::json!(f.stage.as_str()));
                obj.insert("readonly".into(), serde_json::json!(readonly));
                if let Some(m) = f.meta {
                    if let Some(hc) = m.http_code {
                        obj.insert("httpCode".into(), serde_json::json!(hc));
                    }
                    if let Some(rs) = m.result_string {
                        obj.insert("resultString".into(), serde_json::json!(rs));
                    }
                    if let Some(us) = m.user_string {
                        obj.insert("userString".into(), serde_json::json!(us));
                    }
                    if !m.validation.is_empty() {
                        obj.insert("validation".into(), serde_json::json!(m.validation));
                    }
                }
                serde_json::Value::Object(obj)
            }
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

        // enroll accepts optional DTDK_Platform="ios" and rejects arbitrary platform values
        d.clear();
        d.insert("deviceNumber".into(), "00008110-001A2B3C4D5E6F78".into());
        d.insert("name".into(), "Arca iPhone".into());
        d.insert("DTDK_Platform".into(), "ios".into());
        assert!(route("enroll", true, &d).is_ok());
        d.insert("DTDK_Platform".into(), "unknown".into());
        assert!(route("enroll", true, &d).is_err());

        // groups read-only route rejects confirmed=true
        d.clear();
        assert!(route("groups", false, &d).is_ok());
        assert!(route("groups", true, &d).is_err());
    }

    #[test]
    fn record_dev_error_captures_sanitized_5405_structure() {
        clear_dev_error();
        let mut dict = Dictionary::new();
        dict.insert("resultCode".into(), 5405_i64.into());
        dict.insert("httpCode".into(), 200_i64.into());
        dict.insert(
            "resultString".into(),
            "Your development team has reached the maximum number of registered iPhone devices.".into(),
        );
        dict.insert(
            "userString".into(),
            "Device 00008110-001A2B3C4D5E6F78 for user@example.com cannot be added.".into(),
        );
        let mut vm = Dictionary::new();
        vm.insert("validationUserMessage".into(), "Max iPhone devices reached".into());
        dict.insert("validationMessages".into(), Value::Array(vec![Value::Dictionary(vm)]));

        record_dev_error(5405, &dict);
        assert_eq!(RESULT.get(), 5405);
        let meta = take_dev_error().expect("expected DevErrorMeta");
        assert_eq!(meta.code, 5405);
        assert_eq!(meta.http_code, Some(200));
        assert_eq!(
            meta.result_string.as_deref(),
            Some("Your development team has reached the maximum number of registered iPhone devices.")
        );
        let us = meta.user_string.as_deref().unwrap();
        assert!(!us.contains("00008110-001A2B3C4D5E6F78"));
        assert!(!us.contains("user@example.com"));
        assert!(us.contains("[redacted]"));
        assert_eq!(meta.validation, vec!["Max iPhone devices reached".to_string()]);
        clear_dev_error();
    }

    #[test]
    fn auth_diag_tracks_substage_http_45061_and_reprovision() {
        clear_auth_diag();
        end_auth_run();
        assert!(auth_diag_json().is_none());
        assert!(auth_diag_json_if_active().is_none());
        set_auth_substage("get_headers");
        record_provider_http(502);
        record_anisette_code(-45061);
        mark_reprovisioned();
        assert!(is_transient_provider_http());
        // Inactive run keeps frozen P04 failure() contract untouched!
        assert!(auth_diag_json_if_active().is_none());
        let j = auth_diag_json().expect("expected diag json");
        assert_eq!(j["substage"], "get_headers");
        assert_eq!(j["httpCode"], 502);
        assert_eq!(j["anisetteCode"], -45061);
        assert_eq!(j["reprovisioned"], true);
        clear_auth_diag();
        assert!(auth_diag_json().is_none());
    }

    #[test]
    fn auth_diag_tracks_stage2_apple_ec_hsc_http_and_resync() {
        begin_auth_run();
        set_auth_substage("srp_init");
        record_apple_hsc(434);
        mark_resynced();
        set_auth_substage("srp_complete");
        record_apple_ec(-22406);
        record_apple_http(403);
        record_auth_reason("grandslam_error");
        let j = auth_diag_json_if_active().expect("expected active diag");
        assert_eq!(j["substage"], "srp_complete");
        assert_eq!(j["appleEc"], -22406);
        assert_eq!(j["appleHsc"], 434);
        assert_eq!(j["httpCode"], 403);
        assert_eq!(j["reason"], "grandslam_error");
        assert_eq!(j["resynced"], true);
        // HTTP 200 clears stale non-2xx httpCode without erasing appleEc
        record_apple_http(200);
        let j2 = auth_diag_json_if_active().expect("expected active diag");
        assert_eq!(j2["httpCode"], 0);
        assert_eq!(j2["appleEc"], -22406);
        end_auth_run();
        clear_auth_diag();
    }

    #[test]
    fn normalize_client_info_upgrades_outdated_macos_10_only() {
        clear_auth_diag();
        let old = AnisetteClientInfo {
            client_info: "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>".into(),
            user_agent: "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0".into(),
        };
        let upgraded = normalize_client_info(old);
        assert_eq!(upgraded.client_info, MODERN_MAC_CLIENT_INFO);
        assert_eq!(upgraded.user_agent, MODERN_MAC_USER_AGENT);
        assert_eq!(auth_diag_json().unwrap()["clientInfoUpgraded"], true);

        clear_auth_diag();
        let modern = AnisetteClientInfo {
            client_info: "<MacBookPro15,1> <Mac OS X;14.6;23G80> <com.apple.AuthKit/1 (com.apple.akd/1.0)>".into(),
            user_agent: "akd/1.0 CFNetwork/1498.700.2 Darwin/23.6.0".into(),
        };
        let kept = normalize_client_info(modern.clone());
        assert_eq!(kept.client_info, modern.client_info);
        assert_eq!(kept.user_agent, modern.user_agent);
        assert!(auth_diag_json().is_none());
    }

    #[test]
    fn provider_audit_allows_resync_schema_and_blocks_secrets() {
        use crate::provider::audit;
        let resync = r#"{"identifier":"a","adi_pb":"b","sim":"c","device_id":"d","md_lu":"e"}"#;
        assert!(audit(resync, false));
        assert!(!audit(resync, true));
        for secret in ["password", "token", "email", "session", "code", "privateKey"] {
            let mut v: serde_json::Value = serde_json::from_str(resync).unwrap();
            v[secret] = "forbidden".into();
            assert!(!audit(&v.to_string(), false));
        }
    }

    #[test]
    fn probe_anisette_rejects_invalid_origin_offline() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        for bad in ["http://ani.sidestore.io", "https://gsa.apple.com", "not-a-url"] {
            let v = rt.block_on(probe_anisette_async(bad));
            assert_eq!(v["reachable"], false);
            assert_eq!(v["stage"], "origin");
        }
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
        assert!(SessionKey::from_saved(&base) == SessionKey::from_saved(&base));
        assert!(SessionKey::from_saved(&base) != SessionKey::from_saved(&diff_origin));
        assert!(SessionKey::from_saved(&base) != SessionKey::from_saved(&diff_token));
        assert!(SessionKey::from_saved(&base) != SessionKey::from_saved(&diff_account));
        diff_origin.origin = base.origin.clone();
        assert!(SessionKey::from_saved(&base) == SessionKey::from_saved(&diff_origin));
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
