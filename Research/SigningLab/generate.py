"""Build P05 beside the frozen P04 and D13 cores, without changing their source."""
import re, shutil, subprocess, sys
from pathlib import Path

base = Path(__file__).resolve().parent
auth = base.parent / "AuthEngine"
rp_src = base.parent / "TransportPrototype" / "RP"
src, out = map(Path, sys.argv[1:])

subprocess.run([sys.executable, auth / "prepare.py", src, out], check=True)


def replace(file: Path, a: str, b: str) -> None:
    s = file.read_text().replace("\r\n", "\n")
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
# 1b. Enhance generated P05 Anisette recovery (-45061 safe same-origin re-provisioning,
# hsc 434 resync, modern macOS client_info per pinned isideload a0742ec2/Issue #35) & structured
# Stage 1-6 diagnostics without modifying frozen Research/AuthEngine source files!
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
    '        async fn get_anisette_data(&self)->Result<AnisetteDataResponse,Report>{',
    '''        async fn resync(&self, sim: &str) -> Result<AnisetteDataResponse, Report> {
            let record = self.record.lock().unwrap().clone();
            let (Some(id), Some(ref blob)) = (record.identifier, record.adi_pb) else {
                return Ok(AnisetteDataResponse::NeedsProvisioning);
            };
            let state = State { keychain_identifier: id, adi_pb: None };
            let client_info = &self.info;
            let body = serde_json::json!({
                "identifier": BASE64_STANDARD.encode(id),
                "adi_pb": BASE64_STANDARD.encode(blob),
                "sim": sim,
                "device_id": state.get_device_id(),
                "md_lu": hex::encode(state.get_md_lu()),
            });
            crate::bridge::provider_begin();
            crate::bridge::portal::set_auth_substage("anisette_resync");
            crate::bridge::portal::mark_resynced();
            let headers: AnisetteHeaders = crate::provider::fetch(&self.client, &self.url, Some(body.to_string())).await?;
            if matches!(&headers, AnisetteHeaders::Headers { .. }) {
                crate::bridge::provider_end();
            }
            match headers {
                AnisetteHeaders::Headers {
                    machine_id,
                    one_time_password,
                    routing_info,
                } => Ok(AnisetteDataResponse::Data(AnisetteData {
                    machine_id,
                    one_time_password,
                    routing_info,
                    _device_description: client_info.client_info.clone(),
                    device_unique_identifier: state.get_device_id(),
                    _local_user_id: hex::encode(state.get_md_lu()),
                    generated_at: SystemTime::now(),
                })),
                AnisetteHeaders::GetHeadersError { message } => {
                    if message.contains("-45061") {
                        crate::bridge::portal::record_anisette_code(-45061);
                        return Ok(AnisetteDataResponse::IncorrectlyProvisioned);
                    }
                    Err(report!("Failed to resync anisette headers"))
                }
            }
        }
        async fn get_anisette_data(&self)->Result<AnisetteDataResponse,Report>{''',
)
replace(
    out / "src/anisette/mac.rs",
    'let mut ws=crate::provider::Socket::connect(url).await?;',
    'crate::bridge::portal::set_auth_substage("ws_connect");\n        let mut ws=crate::provider::Socket::connect(url).await?;',
)
replace(
    out / "src/provider.rs",
    '        exact(&["identifier", "adi_pb"])',
    '        exact(&["identifier", "adi_pb"]) || exact(&["identifier", "adi_pb", "sim", "device_id", "md_lu"])',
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
    out / "src/policy.rs",
    '    crate::bridge::status(response.status().as_u16() as i64);\n    match response.status().as_u16() {\n        300..=399 => Err(Failure::Redirect),',
    '    let _st = response.status().as_u16() as i64;\n    crate::bridge::portal::record_apple_http(_st);\n    crate::bridge::status(_st);\n    match response.status().as_u16() {\n        300..=399 => { crate::bridge::portal::record_auth_reason("apple_redirect"); Err(Failure::Redirect) }',
)
replace(
    out / "src/policy.rs",
    '            .map_err(|_| Error::middleware(Failure::Transport))?;',
    '            .map_err(|_| { crate::bridge::portal::record_auth_reason("apple_transport"); Error::middleware(Failure::Transport) })?;',
)
replace(
    out / "src/policy.rs",
    'pub(crate) fn check_token_status(status: i64) -> Result<(), crate::SideloadError> {\n    crate::bridge::status(status);',
    'pub(crate) fn check_token_status(status: i64) -> Result<(), crate::SideloadError> {\n    if status != 200 { crate::bridge::portal::record_apple_ec(status); }\n    crate::bridge::status(status);',
)
replace(
    out / "src/auth/grandslam.rs",
    '        let client =\n            Self::build_reqwest_client(debug, proxy_url).context("Failed to build HTTP client")?;',
    '        crate::bridge::portal::set_auth_substage("grandslam_lookup");\n        let client =\n            Self::build_reqwest_client(debug, proxy_url).context("Failed to build HTTP client")?;',
)
replace(
    out / "src/auth/grandslam.rs",
    'crate::bridge::status(result.get_signed_integer("ec").unwrap_or(-1)); bail!(SideloadError::AuthWithMessage(',
    'let _ec = result.get_signed_integer("ec").unwrap_or(-1);\n            crate::bridge::portal::record_apple_ec(_ec);\n            if let Some(_hsc) = result.get_signed_integer("hsc") { crate::bridge::portal::record_apple_hsc(_hsc); }\n            crate::bridge::portal::record_auth_reason("grandslam_error");\n            crate::bridge::status(_ec); bail!(SideloadError::AuthWithMessage(',
)
replace(
    out / "src/auth/apple_account.rs",
    '        let cpd = anisette_data.get_client_provided_data();\n\n        let srp_client = srp::Client::<G2048, Sha256>::new_with_options(false);',
    '        let mut cpd = anisette_data.get_client_provided_data();\n        crate::bridge::portal::set_auth_substage("srp_init");\n\n        let srp_client = srp::Client::<G2048, Sha256>::new_with_options(false);',
)
replace(
    out / "src/auth/apple_account.rs",
    '''        if let Some(sim) = resync_sim(&raw_response) {
            debug!("Anisette resync required (hsc 434); syncing then retrying init");
            let fresh_anisette = self
                .anisette_generator
                .resync(&sim)
                .await
                .context("Anisette resync failed")?;
            let fresh_cpd = fresh_anisette.get_client_provided_data();
            raw_response = self
                .send_init_request(&gs_service_url, &fresh_cpd, &a_pub)
                .await
                .context("Failed to send resynced init request")?;
        }''',
    '''        if let Some(sim) = resync_sim(&raw_response) {
            debug!("Anisette resync required (hsc 434); syncing then retrying init");
            crate::bridge::portal::set_auth_substage("anisette_resync");
            crate::bridge::portal::record_apple_hsc(434);
            let fresh_anisette = self
                .anisette_generator
                .resync(&sim)
                .await
                .context("Anisette resync failed")?;
            cpd = fresh_anisette.get_client_provided_data();
            crate::bridge::portal::set_auth_substage("srp_init");
            raw_response = self
                .send_init_request(&gs_service_url, &cpd, &a_pub)
                .await
                .context("Failed to send resynced init request")?;
        }''',
)
replace(
    out / "src/auth/apple_account.rs",
    '        debug!("Sending proof login request");',
    '        crate::bridge::portal::set_auth_substage("srp_complete");\n        debug!("Sending proof login request");',
)
replace(
    out / "src/auth/apple_account.rs",
    '            .map_err(|e| report!("Negotiation failed, server proof mismatch: {}", e))?;',
    '            .map_err(|e| { crate::bridge::portal::record_auth_reason("server_proof_mismatch"); report!("Negotiation failed, server proof mismatch: {}", e) })?;',
)
replace(
    out / "src/auth/apple_account.rs",
    '"repair" => bail!("additional account action required"),',
    '"repair" => { crate::bridge::portal::set_auth_substage("account_status"); crate::bridge::portal::record_auth_reason("repair_required"); bail!("additional account action required") }',
)
replace(
    out / "src/auth/apple_account.rs",
    '_ => bail!("unsupported authentication state"),',
    '_ => { crate::bridge::portal::set_auth_substage("account_status"); crate::bridge::portal::record_auth_reason("extra_step_unsupported"); bail!("unsupported authentication state") }',
)
replace(
    out / "src/auth/apple_account.rs",
    'bail!("Unexpected authentication status {}", code);',
    '{ crate::bridge::portal::set_auth_substage("account_status"); crate::bridge::portal::record_apple_hsc(code); crate::bridge::portal::record_auth_reason("unexpected_hsc"); bail!("Unexpected authentication status {}", code); }',
)
replace(
    out / "src/auth/apple_account.rs",
    '    pub async fn get_app_token(&mut self, app: &str) -> Result<AppToken, Report> {',
    '    pub async fn get_app_token(&mut self, app: &str) -> Result<AppToken, Report> {\n        crate::bridge::portal::set_auth_substage("app_token");',
)
replace(
    out / "src/auth/two_factor.rs",
    '    pub(crate) async fn send_sms_2fa(&mut self, id: u32) -> Result<LoginState, Report> {',
    '    pub(crate) async fn send_sms_2fa(&mut self, id: u32) -> Result<LoginState, Report> {\n        crate::bridge::portal::set_auth_substage("2fa_sms_send");',
)
replace(
    out / "src/auth/two_factor.rs",
    '    pub(crate) async fn verify_sms_2fa(\n        &mut self,\n        code: String,\n        id: u32,\n    ) -> Result<LoginState, Report> {',
    '    pub(crate) async fn verify_sms_2fa(\n        &mut self,\n        code: String,\n        id: u32,\n    ) -> Result<LoginState, Report> {\n        crate::bridge::portal::set_auth_substage("2fa_sms_verify");',
)
replace(
    out / "src/auth/two_factor.rs",
    '    pub(crate) async fn send_trusted_device_2fa(&mut self) -> Result<(), Report> {',
    '    pub(crate) async fn send_trusted_device_2fa(&mut self) -> Result<(), Report> {\n        crate::bridge::portal::set_auth_substage("2fa_device_send");',
)
replace(
    out / "src/auth/two_factor.rs",
    '    pub(crate) async fn verify_trusted_device_2fa(\n        &mut self,\n        code: String,\n    ) -> Result<LoginState, Report> {',
    '    pub(crate) async fn verify_trusted_device_2fa(\n        &mut self,\n        code: String,\n    ) -> Result<LoginState, Report> {\n        crate::bridge::portal::set_auth_substage("2fa_device_verify");',
)
replace(
    out / "src/auth/two_factor.rs",
    '        let code = code.parse::<i32>().ok()?;',
    '        let code = code.parse::<i32>().ok()?;\n        crate::bridge::portal::record_apple_ec(code as i64);',
)
replace(
    out / "src/auth/two_factor.rs",
    '        if (200..300).contains(&status) {\n            return Ok(SmsSendOutcome::Sent);\n        }',
    '        if (200..300).contains(&status) {\n            return Ok(SmsSendOutcome::Sent);\n        }\n        crate::bridge::portal::record_apple_http(status as i64);',
)
replace(
    out / "src/bridge.rs",
    'fn failure() -> serde_json::Value {\n    serde_json::json!({"failed":if PROVIDER.get(){1}else{STAGE.get()},"code":CODE.get()})\n}',
    'fn failure() -> serde_json::Value {\n    let stage = if PROVIDER.get() { 1 } else { STAGE.get() };\n    let mut obj = serde_json::json!({"failed": stage, "code": CODE.get()});\n    if stage > 0 && let Some(diag) = crate::bridge::portal::auth_diag_json_if_active() {\n        obj["diag"] = diag;\n    }\n    obj\n}',
)
replace(
    out / "src/bridge.rs",
    '    let p = MacProvider {\n        url: input.origin.clone(),\n        client,\n        info,\n        record: record.clone(),\n    };',
    '    let info = crate::bridge::portal::normalize_client_info(info);\n    let p = MacProvider {\n        url: input.origin.clone(),\n        client,\n        info,\n        record: record.clone(),\n    };',
)
replace(
    out / "src/bridge.rs",
    '    stage(6, notify);\n    let teams = session.list_teams().await?;',
    '    stage(6, notify);\n    crate::bridge::portal::set_auth_substage("list_teams");\n    let teams = session.list_teams().await?;',
)
replace(
    out / "src/bridge.rs",
    'Err(_) if CODE.get() == 503 => {',
    'Err(_) if crate::bridge::portal::is_transient_provider_http() => {',
)
replace(
    out / "src/bridge.rs",
    'Ok(serde_json::json!({"saved":saved,"teams":names,"checks":checks}))',
    'let mut ok_json = serde_json::json!({"saved":saved,"teams":names,"checks":checks});\n    if let Some(diag) = crate::bridge::portal::auth_diag_json_if_active() { ok_json["diag"] = diag; }\n    Ok(ok_json)',
)
replace(
    out / "src/bridge.rs",
    '    impl Drop for Reset {\n        fn drop(&mut self) {\n            *ACTIVE.lock().unwrap() = None\n        }\n    }',
    '    impl Drop for Reset {\n        fn drop(&mut self) {\n            crate::bridge::portal::end_auth_run();\n            *ACTIVE.lock().unwrap() = None\n        }\n    }',
)
replace(
    out / "src/bridge.rs",
    '    stage(0, notify);',
    '    crate::bridge::portal::begin_auth_run();\n    stage(0, notify);',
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
