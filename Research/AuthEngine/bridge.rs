// One foreground user action at a time, driven on a dedicated thread.
// The callback carries a closed set of stage numbers, never an error string.
use crate::anisette::mac::{MacProvider, Record};
use crate::auth::apple_account::{AppToken, AppleAccount, TwoFactorCallbackResponse as Reply};
use crate::dev::{
    developer_session::DeveloperSession,
    device_type::{DeveloperDeviceType::Ios, dev_url},
    teams::TeamsApi,
};
use rootcause::prelude::*;
use serde::{Deserialize, Serialize};
use std::{
    cell::Cell,
    ffi::{CStr, CString, c_char},
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;
type Notify = extern "C" fn(i32);
thread_local! {
    static STAGE:Cell<i32>=const{Cell::new(1)};
    static PROVIDER:Cell<bool>=const{Cell::new(false)};
    static CODE:Cell<i64>=const{Cell::new(0)};
}
pub fn provider_begin() {
    PROVIDER.set(true);
    CODE.set(0)
}
pub fn provider_end() {
    PROVIDER.set(false);
    CODE.set(0)
}
pub fn status(code: i64) {
    CODE.set(match code {
        401 | 503 | -80046 | 429 => code,
        _ => 0,
    })
}
fn stage(n: i32, notify: Notify) {
    provider_end();
    STAGE.set(n);
    notify(n)
}
fn failure() -> serde_json::Value {
    serde_json::json!({"failed":if PROVIDER.get(){1}else{STAGE.get()},"code":CODE.get()})
}

#[derive(Deserialize)]
struct Input {
    origin: String,
    email: String,
    password: String,
    saved: Option<Saved>,
    restore: bool,
    consent: bool,
}
#[derive(Serialize, Deserialize)]
struct Saved {
    origin: String,
    record: Record,
    token: String,
    adsid: String,
}
impl Input {
    fn validate(&self) -> Result<(), Report> {
        if !self.consent || self.origin != crate::provider::origin(&self.origin)? {
            bail!("consent")
        }
        if let Some(s) = &self.saved {
            if self.origin != s.origin
                || s.token.is_empty()
                || s.adsid.is_empty()
                || s.record.identifier.is_none()
                || s.record.adi_pb.as_ref().is_none_or(Vec::is_empty)
            {
                bail!("session mismatch")
            }
        }
        if self.restore {
            if self.saved.is_none() || !self.email.is_empty() || !self.password.is_empty() {
                bail!("restore")
            }
        } else if self.email.is_empty() || self.password.is_empty() {
            bail!("input")
        }
        Ok(())
    }
}
struct Active {
    cancel: CancellationToken,
    reply: mpsc::Sender<String>,
}
static ACTIVE: Mutex<Option<Active>> = Mutex::new(None);
#[unsafe(no_mangle)]
pub extern "C" fn arca_cancel() {
    if let Some(a) = ACTIVE.lock().unwrap().as_ref() {
        a.cancel.cancel()
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_code(ptr: *const c_char) -> i32 {
    if ptr.is_null() {
        return 0;
    }
    let bytes = unsafe { CStr::from_ptr(ptr) }.to_bytes();
    if bytes.len() != 6 || !bytes.iter().all(u8::is_ascii_digit) {
        return 0;
    }
    if let Some(a) = ACTIVE.lock().unwrap().as_ref() {
        return a
            .reply
            .try_send(String::from_utf8_lossy(bytes).into_owned())
            .is_ok() as i32;
    }
    0
}

fn membership(team: &crate::dev::teams::DeveloperTeam) -> &'static str {
    let Some(list) = &team.memberships else {
        return "unknown";
    };
    let names: Vec<_> = list.iter().filter_map(|m| m.name.as_deref()).collect();
    match names.as_slice() {
        [name] if name.to_lowercase().contains("free") => "free",
        ["Apple Developer Program"] | ["Apple Developer Enterprise Program"] => "paid",
        _ => "unknown",
    }
}
async fn run(
    mut input: Input,
    notify: Notify,
    rx: mpsc::Receiver<String>,
) -> Result<serde_json::Value, Report> {
    input.validate()?;
    stage(1, notify);
    let client = crate::policy::client()?;
    let info = match crate::provider::info(&client, &input.origin).await {
        Ok(v) => v,
        Err(_) if CODE.get() == 503 => {
            tokio::time::sleep(Duration::from_secs(2)).await;
            CODE.set(0);
            crate::provider::info(&client, &input.origin).await?
        }
        Err(e) => return Err(e),
    };
    let record = Arc::new(Mutex::new(
        input
            .saved
            .as_ref()
            .map(|s| s.record.clone())
            .unwrap_or_default(),
    ));
    let p = MacProvider {
        url: input.origin.clone(),
        client,
        info,
        record: record.clone(),
    };
    stage(2, notify);
    let mut account = AppleAccount::builder(&input.email)
        .anisette_provider(p)
        .err_429_retries(Some(0))
        .build()
        .await?;
    let mut session = if input.restore {
        let saved = input.saved.take().ok_or_else(|| report!("restore"))?;
        DeveloperSession::new(
            AppToken {
                token: saved.token,
                duration: 0,
                expiry: 0,
            },
            saved.adsid,
            account.grandslam_client,
            account.anisette_generator,
        )
    } else {
        let codes = Arc::new(tokio::sync::Mutex::new((rx, 0_u8)));
        account
            .login(&input.password, move |challenge| {
                let codes = codes.clone();
                async move {
                    let mut guard = codes.lock().await;
                    if guard.1 >= 3 {
                        bail!("attempt limit")
                    }
                    guard.1 += 1;
                    if challenge.unknown {
                        return Ok(Reply::SendToDevices);
                    }
                    stage(
                        if guard.1 > 1 && challenge.last_error.is_some() {
                            7
                        } else {
                            3
                        },
                        notify,
                    );
                    let code = tokio::time::timeout(Duration::from_secs(120), guard.0.recv())
                        .await?
                        .ok_or_else(|| report!("cancelled"))?;
                    stage(4, notify);
                    Ok(Reply::SubmitCode(code))
                }
            })
            .await?;
        drop(input.password);
        stage(5, notify);
        DeveloperSession::from_account(&mut account).await?
    };
    stage(6, notify);
    let teams = session.list_teams().await?;
    if session.adsid.is_empty()
        || session.token.token.is_empty()
        || teams.iter().any(|t| t.team_id.is_empty())
    {
        bail!("invalid session")
    }
    let mut checks = Vec::new();
    if let Some(first) = teams.first() {
        for (name, key) in [
            ("listAllDevelopmentCerts", "certificates"),
            ("listAppIds", "appIds"),
            ("listProvisioningProfiles", "provisioningProfiles"),
        ] {
            stage(8, notify);
            let mut body = plist::Dictionary::new();
            body.insert("teamId".into(), first.team_id.clone().into());
            if key == "provisioningProfiles" {
                body.insert("includeTeamProfiles".into(), true.into());
            }
            let result: Result<Vec<plist::Value>, _> = session
                .send_dev_request(&dev_url(name, Ios), body, key)
                .await;
            checks.push(if result.is_ok() {
                1
            } else if PROVIDER.get() {
                -1
            } else {
                CODE.get()
            });
            if result.is_err() && (PROVIDER.get() || matches!(CODE.get(), 401 | 429 | 503 | -80046))
            {
                break;
            }
        }
    }
    let saved = Saved {
        origin: input.origin,
        record: record.lock().unwrap().clone(),
        token: session.token.token,
        adsid: session.adsid,
    };
    let names: Vec<_> = teams
        .iter()
        .map(|t| serde_json::json!({"name":t.name,"type":membership(t),"status":t.status}))
        .collect();
    Ok(serde_json::json!({"saved":saved,"teams":names,"checks":checks}))
}
fn dispatch(bytes: &[u8], notify: Notify) -> serde_json::Value {
    let Ok(input) = serde_json::from_slice::<Input>(bytes) else {
        return serde_json::json!({"failed":0});
    };
    let (reply, rx) = mpsc::channel(1);
    let cancel = CancellationToken::new();
    {
        let mut a = ACTIVE.lock().unwrap();
        if a.is_some() {
            return serde_json::json!({"failed":0});
        }
        *a = Some(Active {
            reply,
            cancel: cancel.clone(),
        });
    }
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            *ACTIVE.lock().unwrap() = None
        }
    }
    let _reset = Reset;
    stage(0, notify);
    let Ok(rt) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return failure();
    };
    rt.block_on(async {
        tokio::select! {
            biased;
            _=cancel.cancelled()=>serde_json::json!({"cancelled":true}),
            out=tokio::time::timeout(Duration::from_secs(300),run(input,notify,rx))=>match out{
                Ok(Ok(v))=>v,
                Ok(Err(_))=>failure(),
                Err(_)=>serde_json::json!({"timeout":true})
            }
        }
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_run(ptr: *const c_char, notify: Notify) -> *mut c_char {
    if ptr.is_null() {
        return std::ptr::null_mut();
    }
    let input = unsafe { CStr::from_ptr(ptr) }.to_bytes();
    std::panic::catch_unwind(|| {
        CString::new(dispatch(input, notify).to_string())
            .unwrap()
            .into_raw()
    })
    .unwrap_or(std::ptr::null_mut())
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(unsafe { CString::from_raw(ptr) })
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn no_implicit_restore_or_rotation() {
        let mut i = Input {
            origin: "https://example.org".into(),
            email: String::new(),
            password: String::new(),
            saved: None,
            restore: true,
            consent: true,
        };
        assert!(i.validate().is_err());
        i.saved = Some(Saved {
            origin: i.origin.clone(),
            record: Record {
                identifier: Some([0; 16]),
                adi_pb: Some(vec![0]),
            },
            token: "fixture".into(),
            adsid: "fixture".into(),
        });
        assert!(i.validate().is_ok());
        let s = serde_json::to_value(&i.saved).unwrap();
        assert!(s.get("password").is_none() && s.get("email").is_none());
        i.consent = false;
        assert!(i.validate().is_err());
        i.consent = true;
        i.origin = "https://example.net".into();
        assert!(i.validate().is_err());
    }
    #[test]
    fn only_report_known_codes() {
        for code in [401, 503, -80046] {
            provider_begin();
            status(code);
            assert_eq!(failure(), serde_json::json!({"failed":1,"code":code}));
        }
        status(123456);
        assert_eq!(failure()["code"], 0);
        provider_end();
    }
    #[test]
    fn no_paid_assumption() {
        for (s, want) in [
            ("Free Provisioning", "free"),
            ("Apple Developer Program", "paid"),
            ("Individual", "unknown"),
        ] {
            let t = serde_json::from_value(
                serde_json::json!({"teamId":"fixture","memberships":[{"name":s}]}),
            )
            .unwrap();
            assert_eq!(membership(&t), want);
        }
    }
}
