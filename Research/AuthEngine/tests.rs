use crate::anisette::{AnisetteClientInfo, AnisetteDataResponse, AnisetteProvider};
use crate::auth::{
    builder::AppleAccountBuilder,
    grandslam::{GrandSlam, GrandSlamErrorChecker},
};
use crate::policy::{AppleOnly, Failure};
use reqwest_middleware::{Middleware, Next};
use rootcause::prelude::*;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

fn run<T>(f: impl Future<Output = T>) -> T {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(f)
}

struct Unavailable(Arc<AtomicUsize>);
impl crate::ApprovedProvider for Unavailable {}
#[async_trait::async_trait]
impl AnisetteProvider for Unavailable {
    async fn get_client_info(&self) -> Result<AnisetteClientInfo, Report> {
        self.0.fetch_add(1, Ordering::SeqCst);
        bail!("synthetic local failure")
    }
    async fn get_anisette_data(&self) -> Result<AnisetteDataResponse, Report> {
        panic!("unexpected generation")
    }
    async fn provision(&mut self, _: &Arc<GrandSlam>, _: bool) -> Result<(), Report> {
        panic!("unexpected provisioning")
    }
    fn reset_anisette_state(&self) -> Result<bool, Report> {
        panic!("unexpected reset")
    }
}

#[test]
fn provider_required() {
    let result = run(AppleAccountBuilder::new("fixture").build());
    assert!(
        result
            .err()
            .unwrap()
            .to_string()
            .contains("approved provider required")
    );
}

#[test]
fn provider_failure_is_terminal() {
    let calls = Arc::new(AtomicUsize::new(0));
    let error = run(AppleAccountBuilder::new("fixture")
        .anisette_provider(Unavailable(calls.clone()))
        .build())
    .err()
    .unwrap();
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert!(!format!("{error:?}").contains("synthetic local failure"));
}

#[test]
fn debug_and_proxy_are_rejected() {
    for builder in [
        AppleAccountBuilder::new("fixture").danger_debug(true),
        AppleAccountBuilder::new("fixture").proxy_url(Some("fixture".into())),
    ] {
        assert!(
            run(builder.build())
                .err()
                .unwrap()
                .to_string()
                .contains("unsafe configuration")
        );
    }
    assert!(GrandSlam::build_reqwest_client(true, None).is_err());
    assert!(GrandSlam::build_reqwest_client(false, Some("fixture".into())).is_err());
}

// Terminal middleware prevents any request, including a policy regression, reaching DNS.
struct Stop(Arc<AtomicUsize>, u16);
#[async_trait::async_trait]
impl Middleware for Stop {
    async fn handle(
        &self,
        _: reqwest::Request,
        _: &mut http::Extensions,
        _: Next<'_>,
    ) -> reqwest_middleware::Result<reqwest::Response> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(http::Response::builder()
            .status(self.1)
            .body("synthetic-body")
            .unwrap()
            .into())
    }
}
fn offline(count: Arc<AtomicUsize>, code: u16) -> reqwest_middleware::ClientWithMiddleware {
    reqwest_middleware::ClientBuilder::new(crate::policy::client().unwrap())
        .with(AppleOnly)
        .with(Stop(count, code))
        .build()
}

#[test]
fn deny_unapproved_before_transport() {
    let count = Arc::new(AtomicUsize::new(0));
    let client = offline(count.clone(), 200);
    for url in [
        "https://example.invalid/",
        "https://gsa.apple.com.example.invalid",
        "https://gsa.apple.com:444",
        "https://fixture@gsa.apple.com",
        "http://gsa.apple.com",
    ] {
        assert_eq!(
            run(client.get(url).send()).unwrap_err().to_string(),
            Failure::Destination.to_string()
        );
    }
    assert_eq!(count.load(Ordering::SeqCst), 0);
    for url in [
        "https://gsa.apple.com",
        "https://developerservices2.apple.com",
    ] {
        assert!(run(client.get(url).send()).is_ok());
    }
    assert_eq!(count.load(Ordering::SeqCst), 2);
}

#[test]
fn redirects_and_http_errors_are_sanitized() {
    for (status, failure) in [
        (301, Failure::Redirect),
        (307, Failure::Redirect),
        (401, Failure::Unauthorized),
        (503, Failure::Unavailable),
    ] {
        let count = Arc::new(AtomicUsize::new(0));
        let client = offline(count.clone(), status);
        let err = run(client.get("https://gsa.apple.com/?fixture").send()).unwrap_err();
        assert_eq!(err.to_string(), failure.to_string());
        assert!(!format!("{err:?}").contains("synthetic-body"));
        assert!(!format!("{err:?}").contains("fixture"));
        assert_eq!(count.load(Ordering::SeqCst), 1);
    }
}

#[test]
fn apple_rejection_retains_only_code() {
    let mut dict = plist::Dictionary::new();
    dict.insert("ec".into(), (-80046_i64).into());
    dict.insert("em".into(), "synthetic-body".into());
    let err = dict.check_grandslam_error().unwrap_err();
    assert!(err.to_string().contains("-80046"));
    assert!(!format!("{err:?}").contains("synthetic-body"));
}

#[test]
fn sms_failures_never_render_response_text() {
    use crate::auth::apple_account::AppleAccount;
    let raw = "synthetic-private-body";
    let err = AppleAccount::parse_sms_error(raw.into(), 400).unwrap_err();
    assert!(!format!("{err:?}").contains(raw));
    let err = AppleAccount::classify_sms_send_response(400, raw, 1)
        .err()
        .unwrap();
    assert!(!format!("{err:?}").contains(raw));
    let json = r#"{"serviceErrors":[{"code":"-1","title":"synthetic-private-body","message":"synthetic-private-body"}]}"#;
    let parsed = AppleAccount::parse_sms_service_error(json).unwrap();
    assert_eq!(parsed.code, "-1");
    assert!(!format!("{parsed:?}").contains(raw));
}

#[test]
fn no_sensitive_attachment_even_with_verbose_environment() {
    use crate::util::plist::PlistDataExtract;
    let mut dict = plist::Dictionary::new();
    dict.insert("private".into(), "synthetic-private-body".into());
    let err = dict.get_string("absent").unwrap_err();
    assert!(!format!("{err:?}").contains("synthetic-private-body"));
    assert!(!tracing::enabled!(tracing::Level::ERROR));
}

#[test]
fn rejected_untrusted_certificate() {
    // Only the lower TLS layer is tested here. The Apple-only middleware rejects loopback.
    let port = std::env::var("ARCA_TEST_PORT")
        .unwrap()
        .parse::<u16>()
        .unwrap();
    let url = format!("https://127.0.0.1:{port}/");
    let error = run(async { crate::policy::client().unwrap().get(url).send().await }).unwrap_err();
    assert!(error.is_connect());
    let details = format!("{error:?}").to_lowercase();
    assert!(details.contains("certificate") || details.contains("unknownissuer"));
}

#[test]
fn developer_error_beats_data_and_omits_messages() {
    use crate::policy::check_developer_response;
    let mut dict = plist::Dictionary::new();
    dict.insert("teams".into(), plist::Value::Array(Vec::new()));
    dict.insert("userString".into(), "private-body".into());
    assert!(check_developer_response(&dict).is_err());
    dict.insert("resultCode".into(), "success".into());
    assert!(check_developer_response(&dict).is_err());
    dict.insert("resultCode".into(), (-80046_i64).into());
    let err = check_developer_response(&dict).unwrap_err();
    assert!(err.to_string().contains("-80046"));
    assert!(!format!("{err:?}").contains("private-body"));
    dict.insert("resultCode".into(), 0_i64.into());
    assert!(check_developer_response(&dict).is_ok());
}

#[test]
fn token_rejection_distinct_from_transport_failure() {
    assert!(matches!(
        crate::policy::check_token_status(-80046),
        Err(crate::SideloadError::TokenRejected(-80046))
    ));
    assert!(crate::policy::check_token_status(0).is_err());
    assert!(crate::policy::check_token_status(200).is_ok());
}

#[test]
fn pin_one_https_origin() {
    for bad in [
        "http://example.org",
        "https://a:b@example.org",
        "https://example.org/?key=1",
        "https://example.org/path",
        "https://example.org#abc",
        "https://gsa.apple.com",
        "https://user@example.org",
        "https://localhost",
    ] {
        assert!(crate::provider::origin(bad).is_err());
    }
    assert_eq!(
        crate::provider::origin("https://example.org/").unwrap(),
        "https://example.org"
    );
}
#[test]
fn provider_wire_contract() {
    use crate::provider::audit;
    let fixture = r#"{"identifier":"synthetic","adi_pb":"fixture"}"#;
    assert!(audit(fixture, false));
    assert!(!audit(fixture, true));
    for key in [
        "password",
        "session",
        "code",
        "token",
        "email",
        "privateKey",
    ] {
        let mut v: serde_json::Value = serde_json::from_str(fixture).unwrap();
        v[key] = "fixture".into();
        assert!(!audit(&v.to_string(), false));
        assert!(!audit(&v.to_string(), true));
    }
    assert!(audit(r#"{"identifier":"fixture"}"#, true));
    assert!(audit(r#"{"spim":"fixture"}"#, true));
    assert!(audit(r#"{"ptm":"fixture","tk":"fixture"}"#, true));
    assert!(!audit(r#"{"identifier":{"secret":1}}"#, true));
}

#[test]
fn ffi_requires_consent_and_cancellation_releases_active_slot() {
    use crate::bridge::{arca_cancel, arca_free, arca_run};
    use std::ffi::{CStr, CString};
    extern "C" fn cancel(_: i32) {
        arca_cancel()
    }
    extern "C" fn ignore(_: i32) {}
    let input = CString::new(
        serde_json::json!({
            "consent": false, "origin":"https://example.org", "email":"synthetic",
            "password":"fixture", "restore":false
        })
        .to_string(),
    )
    .unwrap();
    for (callback, expected) in [
        (
            cancel as extern "C" fn(i32),
            serde_json::json!({"cancelled":true}),
        ),
        (ignore, serde_json::json!({"failed":0,"code":0})),
    ] {
        unsafe {
            let ptr = arca_run(input.as_ptr(), callback);
            assert!(!ptr.is_null());
            let value: serde_json::Value =
                serde_json::from_slice(CStr::from_ptr(ptr).to_bytes()).unwrap();
            arca_free(ptr);
            assert_eq!(value, expected);
        }
    }
}
