"""Build P05 beside the frozen P04 and D13 cores, without changing their source."""
import re, shutil, subprocess, sys
from pathlib import Path

base = Path(__file__).resolve().parent
auth = base.parent / "AuthEngine"
rp_src = base.parent / "TransportPrototype" / "RP"
src, out = map(Path, sys.argv[1:])

subprocess.run([sys.executable, auth / "prepare.py", src, out], check=True)


def replace(file: Path, a: str, b: str) -> None:
    s = file.read_text()
    assert s.count(a) == 1, f"Expected unique match in {file.name}: {a!r}"
    file.write_text(s.replace(a, b))


# 1. Expose internal P04 developer portal bridge (same as prior P05)
replace(
    out / "src/dev/developer_session.rs",
    "    async fn send_dev_request_internal(",
    "    pub(crate) async fn send_dev_request_internal(",
)
with (out / "src/bridge.rs").open("a") as f:
    f.write("\nmod portal {\n" + (base / "portal.rs").read_text() + "\n}\n")
replace(out / "src/bridge.rs", "mod portal {", "pub(crate) mod portal {")
replace(
    out / "src/policy.rs",
    "crate::bridge::status(code);",
    "crate::bridge::portal::record_dev_error(code, dict); crate::bridge::status(code);",
)
# 1b. Enhance generated P05 Anisette recovery (-45061 safe same-origin re-provisioning) & structured
# diagnostics without modifying frozen Research/AuthEngine source files!
replace(
    out / "src/anisette/mac.rs",
    'if force{bail!("registration expired")}',
    'if force { crate::bridge::portal::mark_reprovisioned(); } crate::bridge::portal::set_auth_substage("provisioning_ws");',
)
replace(
    out / "src/anisette/mac.rs",
    'crate::bridge::provider_begin();\n            let headers:AnisetteHeaders=',
    'crate::bridge::provider_begin();\n            crate::bridge::portal::set_auth_substage("get_headers");\n            let headers:AnisetteHeaders=',
)
replace(
    out / "src/anisette/mac.rs",
    'return Ok(AnisetteDataResponse::IncorrectlyProvisioned);',
    'crate::bridge::portal::record_anisette_code(-45061);\n                    return Ok(AnisetteDataResponse::IncorrectlyProvisioned);',
)
replace(
    out / "src/anisette/mac.rs",
    'let mut ws=crate::provider::Socket::connect(url).await?;',
    'crate::bridge::portal::set_auth_substage("ws_connect");\n        let mut ws=crate::provider::Socket::connect(url).await?;',
)
replace(
    out / "src/provider.rs",
    'crate::bridge::status(response.status().as_u16() as i64);',
    'let _st = response.status().as_u16() as i64; crate::bridge::portal::record_provider_http(_st); crate::bridge::status(_st);',
)
replace(
    out / "src/provider.rs",
    'pub async fn info(client: &Client, base: &str) -> Result<AnisetteClientInfo, Report> {',
    'pub async fn info(client: &Client, base: &str) -> Result<AnisetteClientInfo, Report> {\n    crate::bridge::portal::set_auth_substage("client_info");',
)
replace(
    out / "src/bridge.rs",
    'fn failure() -> serde_json::Value {\n    serde_json::json!({"failed":if PROVIDER.get(){1}else{STAGE.get()},"code":CODE.get()})\n}',
    'fn failure() -> serde_json::Value {\n    let stage = if PROVIDER.get() { 1 } else { STAGE.get() };\n    let mut obj = serde_json::json!({"failed": stage, "code": CODE.get()});\n    if stage > 0 && let Some(diag) = crate::bridge::portal::auth_diag_json() {\n        obj["diag"] = diag;\n    }\n    obj\n}',
)
replace(
    out / "src/bridge.rs",
    'Err(_) if CODE.get() == 503 => {',
    'Err(_) if crate::bridge::portal::is_transient_provider_http() => {',
)
replace(
    out / "src/bridge.rs",
    'Ok(serde_json::json!({"saved":saved,"teams":names,"checks":checks}))',
    'let mut ok_json = serde_json::json!({"saved":saved,"teams":names,"checks":checks});\n    if let Some(diag) = crate::bridge::portal::auth_diag_json() { ok_json["diag"] = diag; }\n    Ok(ok_json)',
)
replace(
    out / "src/bridge.rs",
    '    stage(0, notify);',
    '    crate::bridge::portal::clear_auth_diag();\n    stage(0, notify);',
)

# 2. Bridge frozen D13 RP crate as local rlib dependency + trusted UDID query module
rp_out = out / "rp"
(rp_out / "src").mkdir(parents=True, exist_ok=True)
rp_toml = (rp_src / "Cargo.toml").read_text()
rp_toml = rp_toml.replace('crate-type = ["staticlib"]', 'crate-type = ["rlib"]')
rp_toml = re.sub(r"\n\[profile\.release\][\s\S]*?(?=\n\[|\Z)", "\n", rp_toml)
(rp_out / "Cargo.toml").write_text(rp_toml)
(rp_out / "src/lib.rs").write_text(
    (rp_src / "src/lib.rs").read_text() + "\npub mod device;\n"
)
shutil.copyfile(base / "device.rs", rp_out / "src/device.rs")

replace(
    out / "Cargo.toml",
    "[dependencies]\n",
    '[dependencies]\narca_rp = { path = "rp" }\n',
)

# Seed merged Cargo.lock from both frozen lockfiles so pinned versions are preserved
def parse_lock_blocks(text: str):
    parts = text.split("\n[[package]]\n")
    header = parts[0]
    blocks = []
    for part in parts[1:]:
        name = re.search(r'^name = "([^"]+)"', part, re.M).group(1)
        version = re.search(r'^version = "([^"]+)"', part, re.M).group(1)
        source_m = re.search(r'^source = "([^"]+)"', part, re.M)
        source = source_m.group(1) if source_m else ""
        blocks.append(((name, version, source), part.strip()))
    return header, blocks

header_a, blocks_a = parse_lock_blocks((out / "Cargo.lock").read_text())
_, blocks_b = parse_lock_blocks((rp_src / "Cargo.lock").read_text())
merged = {}
for key, body in blocks_a + blocks_b:
    if key[0] == "arca-auth-policy":
        if '"arca_rp",' not in body:
            body = body.replace("dependencies = [\n", 'dependencies = [\n "arca_rp",\n', 1)
    if key not in merged:
        merged[key] = body
sorted_blocks = [merged[k] for k in sorted(merged.keys())]
(out / "Cargo.lock").write_text(
    header_a + "\n\n[[package]]\n" + "\n\n[[package]]\n".join(sorted_blocks) + "\n"
)

# Export C ABI forwarding wrappers from root staticlib so linker always retains D13 symbols
with (out / "src/lib.rs").open("a") as f:
    f.write(
        """
#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_rp_probe(
    action: u8,
    bytes: *const u8,
    len: usize,
    ip: u32,
    port: u16,
    ctx: *mut std::ffi::c_void,
    notify: extern "C" fn(*mut std::ffi::c_void, i32) -> bool,
    save: extern "C" fn(*mut std::ffi::c_void, *const u8, usize) -> bool,
) -> i32 {
    unsafe { arca_rp::arca_probe(action, bytes, len, ip, port, ctx, notify, save) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn arca_rp_udid(
    bytes: *const u8,
    len: usize,
    ip: u32,
    port: u16,
    ctx: *mut std::ffi::c_void,
    notify: extern "C" fn(*mut std::ffi::c_void, i32) -> bool,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    unsafe {
        arca_rp::device::arca_rp_udid_impl(bytes, len, ip, port, ctx, notify, out_buf, out_cap)
    }
}
"""
    )

# 3. Compose Lab.swift with SigningScene & P05 Panel without modifying frozen AuthEngine/Lab.swift
ui = out / "Lab.swift"
ui.write_text((auth / "Lab.swift").read_text() + "\n" + (base / "Panel.swift").read_text())
replace(
    ui,
    """@main
final class App: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let win = UIWindow(frame: UIScreen.main.bounds)
        win.rootViewController = Lab()
        win.makeKeyAndVisible()
        window = win
        return true
    }
}""",
    """@main
final class App: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        true
    }
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        config.delegateClass = SigningScene.self
        return config
    }
}""",
)
replace(
    ui,
    "        resumeSession()\n    }",
    "        loadLocalSessionState()\n    }",
)
replace(
    ui,
    "                self.execute(saved,restore:false)",
    "                // Fresh login starts with clean Anisette state so stale adi_pb never poisons a new Apple ID;\n                // existing Keychain session remains untouched until the new login succeeds.\n                self.execute(nil,restore:false)",
)
replace(
    ui,
    "try CredentialStore.remove()",
    "try CredentialStore.remove()\n                arca_portal_invalidate()\n                SigningPanel.clearResourceCaches()\n                self.handleSessionCleared()",
)
replace(
    ui,
    """    func finish(_ data:Data?,restored:Bool) {
        let stopped = stopping
        setBusy(false)""",
    """    func finish(_ data:Data?,restored:Bool) {
        let stopped = stopping
        setBusy(false)
        defer { deliverPendingExternalIfNeeded() }
        if handleStructuredAuthFinish(data, restored: restored, stopped: stopped) { return }""",
)
replace(
    ui,
    'title.text = "Arca · P04"',
    'title.text = "Arca · P05"\n        SigningPanel.cleanup()\n        let sign=UIButton(type:.system)\n        sign.setTitle("本地签名与资源预检",for:.normal)\n        sign.addTarget(self,action:#selector(signingLab),for:.touchUpInside)\n        let probeAni=UIButton(type:.system)\n        probeAni.setTitle("检测 Mac 辅助服务（只读）",for:.normal)\n        probeAni.addTarget(self,action:#selector(probeAnisetteService),for:.touchUpInside)',
)
replace(ui, "[title,status,code", "[title,sign,probeAni,status,code")
(out / "Combined.h").write_text(
    (auth / "Bridge.h").read_text() + "\n" + (base / "P5.h").read_text()
)
