"""Generate a private evaluation crate outside the checkout. No Apple resources."""
import re, shutil, subprocess, sys
from pathlib import Path

pin = "aa13fece9b77eee5f16c682a1e36d3306a9befc9"
base = Path(__file__).resolve().parent
upstream, out = map(Path, sys.argv[1:])
if out.exists():
    sys.exit("Choose a new output directory")
def read(path):
    return subprocess.check_output(["git", "-C", upstream, "show", pin + ":isideload/src/" + path]).decode()
def write(path, data):
    target = out / "src" / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(data)

# Only the authentication and read-only team modules. No default engine or global error hooks.
write("lib.rs", (base/"engine.rs").read_text())
for path in ["policy.rs","tests.rs","bridge.rs","provider.rs"]:
    write(path, (base/path).read_text())
shutil.copyfile(base/"Cargo.toml.in", out/"Cargo.toml")
for path in ["Cargo.lock","isideload-LICENSE"]:
    shutil.copyfile(base/path, out/path)
for path in ["dev/teams.rs", "dev/device_type.rs"]:
    source=read(path)
    if path=="dev/teams.rs":
        source=source.replace("pub team_id: String,", "pub team_id: String, pub memberships: Option<Vec<Membership>>,")
        source+="\n#[derive(Clone,Debug,Deserialize)] pub struct Membership {pub name:Option<String>}\n"
    write(path,source)
write("auth/mod.rs", read("auth/mod.rs").replace("pub mod middleware;",""))
write("anisette/mod.rs",read("anisette/mod.rs").replace("pub mod remote_v3;","pub mod mac;"))
callbacks = read("util/callbacks.rs").split("pub trait MaxCertsCallback")[0]
write("util/callbacks.rs", "\n".join(line for line in callbacks.splitlines() if not any(
    prefix in line for prefix in ["std::pin","dev::certificates","sideload::"])))
plist = read("util/plist.rs")
plist = plist[:plist.index("pub struct Sensitive")] + plist[plist.index("pub trait PlistDataExtract"):]
plist = plist.replace(".attach(SensitivePlistAttachment::new(self.clone()))","")
plist = re.sub(r'\.attach\(SensitivePlistAttachment::new\(\s*dict.*?\n\s*\)\)', '', plist)
write("util/plist.rs",plist.replace("use plist_macro::pretty_print_dictionary;","").replace("use tracing::error;",""))

builder = read("auth/builder.rs").replace(", remote_v3::RemoteV3AnisetteProvider","")
builder = builder.replace("impl AnisetteProvider + Send + Sync", "impl crate::ApprovedProvider + Send + Sync")
builder = builder[:builder.index("    /// Set an anisette provider")] + builder[builder.index("    pub fn anisette_provider"):]
builder = builder[:builder.index("        let anisette_generator = match")] + """
        if debug || self.proxy_url.is_some() { bail!("unsafe configuration"); }
        let anisette_generator = self.anisette_generator.ok_or_else(|| report!("approved provider required"))?;
""" + builder[builder.index("        AppleAccount::new("):]
write("auth/builder.rs",builder.replace("Some(10)","Some(0)").replace("AnisetteDataGenerator, AnisetteProvider","AnisetteDataGenerator"))
gs = read("auth/grandslam.rs")
gs = gs[gs.index("use plist::Dictionary;"):].replace("use plist_macro::pretty_print_dictionary;","")
gs = gs.replace('#[cfg(not(feature = "wasm"))]\nuse reqwest::Certificate;', '')
gs = gs.replace('#[cfg(not(feature = "wasm"))]\nuse crate::sideload::cert_identity::APPLE_ROOT;', '')
gs = gs[:gs.index("        #[cfg(not(feature = \"wasm\"))]\n        let cert")] + """
        if debug || proxy_url.is_some() { bail!("unsafe configuration"); }
        Ok(MwClientBuilder::new(crate::policy::client()?).with(crate::policy::AppleOnly).build())
""" + gs[gs.index("    }\n}\n\npub trait GrandSlamErrorChecker"):]
gs = gs.replace('result.get_str("em").unwrap_or("Unknown error").to_string()', 'String::new()')
gs = gs.replace(".attach_with(|| resp.clone())","").replace(".attach(pretty_print_dictionary(&dict))","")
gs=gs.replace("bail!(SideloadError::AuthWithMessage(",'crate::bridge::status(result.get_signed_integer("ec").unwrap_or(-1)); bail!(SideloadError::AuthWithMessage(')
write("auth/grandslam.rs",gs.replace("use reqwest::{\n    ClientBuilder,", "use reqwest::{"))
account = read("auth/apple_account.rs").split("fn censor_email(")[0]
account = account.replace("censor_email(&self.email)", '"[redacted]"').replace(".attach_with(|| SensitivePlistAttachment::new(spd.clone()))","")
account = account.replace("{PlistDataExtract, SensitivePlistAttachment}", "PlistDataExtract")
account = account.replace('.context("Failed to get anisette client info")?', '.map_err(|_| report!("approved provider unavailable"))?')
account = account[:account.index("        if status != 200 {",account.index('let token: Dictionary'))] + """
        crate::policy::check_token_status(status)?;
""" + account[account.index("        let token_dict = token"):]
account = account.replace('"repair" => LoginState::LoggedIn,', '"repair" => bail!("additional account action required"),')
account = account.replace('unknown => LoginState::NeedsExtraStep(unknown.to_string()),', '_ => bail!("unsupported authentication state"),')
account = account.replace('warn!("Unknown status code {}: {:?}", code, status);','bail!("Unexpected authentication status {}", code);')
account = account.replace('warn!("Unknown status code (invalid integer): {:?}", status);','bail!("Invalid authentication status");')
write("auth/apple_account.rs",account)
two = read("auth/two_factor.rs").replace(".attach_with(|| res.clone())","")
two = two[:two.index("        let title = first_error")] + """
        let code = code.parse::<i32>().ok()?;
        Some(SMSTwoFactorError {
            code: code.to_string(),
            title: "Verification failed".into(),
            message: String::new(),
        })
    }

""" + two[two.index("    pub(crate) fn parse_sms_error"):]
two = re.sub(r'\{\}: \{\}",\s*status,\s*text\b', '{}", status', two)
two = two.replace('status {}): {}",\n            status,\n            text','status {})", status')
write("auth/two_factor.rs",two)
dev = read("dev/developer_session.rs")
dev = dev[:dev.index("pub use super::app_groups")] + dev[dev.index("#[derive(Clone)]"):]
dev = dev[:dev.index("        // All this error handling")] + """
        crate::policy::check_developer_response(&dict)?;
        Ok(dict)
    }

""" + dev[dev.index("    pub async fn send_dev_request<T"):]
dev = dev.replace("Result<(Dictionary, Option<SideloadError>), Report>", "Result<Dictionary, Report>")
dev = dev[:dev.index("        let (dict, server_error)")] + """
        let dict = self.send_dev_request_internal(url, body).await?;
        dict.get_struct(response_key).map_err(|_| report!("invalid developer response"))
    }
}
"""
dev=dev.replace("    token: AppToken,","    pub(crate) token: AppToken,",1).replace("    adsid: String,","    pub(crate) adsid: String,",1)
write("dev/developer_session.rs",dev.replace("    SideloadError,","").replace("use tracing::{error, warn};","").replace("AnisetteDataGenerator, AnisetteProvider","AnisetteDataGenerator").replace("use tokio::sync::RwLock;",""))
sys.dont_write_bytecode=True
import v3
v3.generate(read,write)
for path in (out/"src").rglob("*.rs"):
    # Native targets only. Do not compile any wasm proxy variant.
    code = path.read_text()
    code = code.replace('#[cfg_attr(feature = "wasm", async_trait::async_trait(?Send))]','')
    code = code.replace('#[cfg_attr(not(feature = "wasm"), async_trait::async_trait)]','#[async_trait::async_trait]')
    code = code.replace('#[cfg(not(feature = "wasm"))] debug: bool,','debug: bool,')
    code = code.replace('#[cfg(feature = "wasm")] _debug: bool,','')
    path.write_text(code)
    for denied in ["RemoteV3", "remote_v3", "danger_accept_invalid_certs", "DEBUG_SENSITIVE", ".attach(", ".attach_with("]:
        if denied in path.read_text():
            sys.exit("unexpected upstream capability in " + path.name)
