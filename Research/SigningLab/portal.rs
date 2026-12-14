use super::*;
use crate::anisette::AnisetteDataGenerator;
use crate::dev::device_type::DeveloperDeviceType::Any;
use base64::prelude::*;
use plist::{Dictionary, Value};
use tokio::sync::RwLock;
#[derive(Deserialize)]
struct Request {
    saved: Saved,
    op: String,
    team: String,
    params: String,
    confirmed: bool,
}
fn route(op: &str, confirmed: bool, args: &Dictionary) -> Result<String, Report> {
    let (method, keys, write): (&str, &[&str], bool) = match op {
        "teams" => ("listTeams", &[], false),
        "certs" => ("listAllDevelopmentCerts", &[], false),
        "issue" => (
            "submitDevelopmentCSR",
            &["csrContent", "machineId", "machineName"],
            true,
        ),
        "ids" => ("listAppIds", &[], false),
        "register" => ("addAppId", &["identifier", "name"], true),
        "devices" => ("listDevices", &[], false),
        "enroll" => ("addDevice", &["deviceNumber", "name"], true),
        "profiles" => ("listProvisioningProfiles", &["includeTeamProfiles"], false),
        "download" => (
            "downloadProvisioningProfile",
            &["provisioningProfileId"],
            false,
        ),
        "profile" => ("downloadTeamProvisioningProfile", &["appIdId"], true),
        _ => bail!("not supported"),
    };
    if write != confirmed
        || args.len() != keys.len()
        || keys.iter().any(|k| match args.get(*k) {
            Some(Value::String(v)) => v.is_empty() || v.len() > 8192,
            Some(Value::Boolean(true)) => *k != "includeTeamProfiles",
            _ => true,
        })
    {
        bail!("consent or parameters")
    }
    Ok(dev_url(method, if op == "teams" { Any } else { Ios }))
}
async fn execute(req: Request) -> Result<String, Report> {
    let mut params: Dictionary = plist::from_bytes(&BASE64_STANDARD.decode(req.params)?)?;
    let url = route(&req.op, req.confirmed, &params)?;
    if req.op != "teams" {
        if req.team.is_empty() {
            bail!("team required")
        }
        params.insert("teamId".into(), req.team.into());
    }
    let s = req.saved;
    if s.token.is_empty()
        || s.adsid.is_empty()
        || s.record.identifier.is_none()
        || s.record.adi_pb.is_none()
    {
        bail!("invalid session")
    }
    let client = crate::policy::client()?;
    let info = crate::provider::info(&client, &s.origin).await?;
    let gs = Arc::new(crate::auth::grandslam::GrandSlam::new(info.clone(), false, None).await?);
    let provider = MacProvider {
        url: s.origin,
        client,
        info,
        record: Arc::new(Mutex::new(s.record)),
    };
    let mut session = DeveloperSession::new(
        AppToken {
            token: s.token,
            duration: 0,
            expiry: 0,
        },
        s.adsid,
        gs,
        AnisetteDataGenerator::new(Arc::new(RwLock::new(provider))),
    );
    let dict = session.send_dev_request_internal(&url, params).await?;
    let mut buf = Vec::new();
    plist::to_writer_binary(&mut buf, &dict)?;
    Ok(BASE64_STANDARD.encode(buf))
}
thread_local! {pub static RESULT:Cell<i64>=const{Cell::new(0)};}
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
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()?;
        let result = rt
            .block_on(async { tokio::time::timeout(Duration::from_secs(80), execute(req)).await });
        let json = match result {
            Ok(Ok(data)) => serde_json::json!({"result":data}),
            _ => serde_json::json!({"error":if RESULT.get()!=0{RESULT.get()}else{CODE.get()}}),
        };
        Some(CString::new(json.to_string()).ok()?.into_raw())
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}
#[cfg(test)]
#[test]
fn consent_and_no_revocation() {
    let mut d = Dictionary::new();
    for op in ["revoke", "delete", "issue", "register", "enroll", "profile"] {
        assert!(route(op, false, &d).is_err());
    }
    assert!(route("revoke", true, &d).is_err());
    for (op, fields) in [
        ("issue", vec!["machineId", "machineName", "csrContent"]),
        ("register", vec!["name", "identifier"]),
        ("enroll", vec!["deviceNumber", "name"]),
        ("profile", vec!["appIdId"]),
    ] {
        d.clear();
        for key in fields {
            d.insert(key.into(), "fixture".into());
        }
        assert!(route(op, false, &d).is_err());
        assert!(
            route(op, true, &d)
                .unwrap()
                .starts_with("https://developerservices2.apple.com/")
        );
        d.insert("privateKey".into(), "fixture".into());
        assert!(route(op, true, &d).is_err());
    }
}
