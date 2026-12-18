use idevice::{
    afc::{opcode::AfcFopenMode, AfcClient},
    installation_proxy::InstallationProxyClient,
    misagent::MisagentClient,
    remote_pairing::{
        connect_tls_psk_tunnel_native, RemotePairingClient, RpPairingFile, RpPairingSocket,
    },
    rsd::RsdHandshake,
    springboardservices::SpringBoardServicesClient,
    tcp::adapter::Adapter,
};
use std::{
    fs::File,
    io::Read,
    net::{Ipv4Addr, SocketAddr},
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::{net::TcpStream, time::timeout};

/// Aligned with D12/D13 verified baseline (`RP/src/lib.rs:345`, `device.rs:191`)
/// to prevent Tokio/CDTunnel async state-machine stack overflows on iOS.
const P6_WORKER_STACK_BYTES: usize = 8 * 1024 * 1024;

static LAST_P6_ERROR: Mutex<Option<String>> = Mutex::new(None);

fn clear_last_error() {
    let mut g = LAST_P6_ERROR.lock().unwrap_or_else(|e| e.into_inner());
    *g = None;
}

fn set_last_error(raw: String) {
    let cleaned: String = raw
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .take(512)
        .collect();
    let trimmed = cleaned.trim().to_owned();
    if !trimmed.is_empty() {
        let mut g = LAST_P6_ERROR.lock().unwrap_or_else(|e| e.into_inner());
        *g = Some(trimmed);
    }
}

pub fn take_last_error() -> Option<String> {
    let mut g = LAST_P6_ERROR.lock().unwrap_or_else(|e| e.into_inner());
    g.take()
}

pub struct ListedAppInfo {
    pub bundle_id: String,
    pub name: String,
    pub version: String,
    pub build: String,
    pub signer: String,
    pub team_id: String,
    pub app_id_prefix: String,
    pub icon_path: Option<String>,
}

pub struct ListedDeviceState {
    pub apps: Vec<ListedAppInfo>,
    pub profiles: Vec<Vec<u8>>,
    pub profiles_ok: bool,
}

fn valid_peer(ip: Ipv4Addr, port: u16) -> bool {
    (ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || (ip.octets()[0] == 100 && (64..128).contains(&ip.octets()[1])))
        && port > 1023
        && port != 62078
}

fn parse_record(bytes: &[u8]) -> Result<RpPairingFile, i32> {
    if bytes.is_empty() || bytes.len() > 131072 {
        return Err(5);
    }
    let key = RpPairingFile::from_bytes(bytes).map_err(|_| 5)?;
    if key.identifier.trim().is_empty()
        || key.identifier.len() > 256
        || key.e_private_key.verifying_key() != key.e_public_key
        || !key.is_paired()
    {
        return Err(5);
    }
    Ok(key)
}

fn extract_team_id_from_signer(signer: &str) -> String {
    if let (Some(open), Some(close)) = (signer.rfind('('), signer.rfind(')')) {
        if close > open + 1 {
            let cand = signer[open + 1..close].trim();
            if cand.len() == 10 && cand.bytes().all(|b| b.is_ascii_alphanumeric()) {
                return cand.to_ascii_uppercase();
            }
        }
    }
    String::new()
}

async fn open_rsd_tunnel(
    peer: SocketAddr,
    mut key: RpPairingFile,
) -> Result<(idevice::tcp::handle::AdapterHandle, RsdHandshake), i32> {
    let stream = TcpStream::connect(peer).await.map_err(|e| {
        set_last_error(format!("rp tcp connect: {e}"));
        match e.kind() {
            std::io::ErrorKind::ConnectionRefused => 9,
            std::io::ErrorKind::PermissionDenied => 10,
            _ => 1,
        }
    })?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "Arca");
    let hello = client.attempt_pair_verify().await.map_err(|e| {
        set_last_error(format!("rp hello: {e}"));
        1
    })?;
    let version = hello
        .as_dictionary()
        .and_then(|v| v.get("wireProtocolVersion"))
        .and_then(|v| v.as_unsigned_integer());
    if !matches!(version, Some(1..)) {
        return Err(1);
    }
    client.validate_pairing(&mut key).await.map_err(|e| {
        set_last_error(format!("rp validate: {e}"));
        1
    })?;
    let port = client.create_tcp_listener().await.map_err(|e| {
        set_last_error(format!("rp listener: {e}"));
        1
    })?;
    if port <= 1023 || port == 62078 {
        return Err(1);
    }
    let data = TcpStream::connect((peer.ip(), port)).await.map_err(|e| {
        set_last_error(format!("rp data tcp: {e}"));
        1
    })?;
    let link = connect_tls_psk_tunnel_native(data, client.encryption_key())
        .await
        .map_err(|e| {
            set_last_error(format!("rp tls psk: {e}"));
            1
        })?;
    let info = &link.info;
    let mtu = info.mtu as usize;
    let rsd = info.server_rsd_port;
    if !(1280..=65535).contains(&mtu) || rsd == 0 {
        return Err(1);
    }
    let local = info.client_address.parse().map_err(|_| 1)?;
    let remote = info.server_address.parse().map_err(|_| 1)?;
    let mut adapter = Adapter::new(Box::new(link.into_inner()), local, remote);
    adapter.set_mss(mtu - 60);
    let mut handle = adapter.to_async_handle();
    let rsd_stream = handle.connect(rsd).await.map_err(|e| {
        set_last_error(format!("rsd connect: {e}"));
        1
    })?;
    let services = RsdHandshake::new(rsd_stream).await.map_err(|e| {
        set_last_error(format!("rsd handshake: {e}"));
        1
    })?;
    Ok((handle, services))
}

fn sanitize_icon_filename(bundle_id: &str) -> String {
    bundle_id
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

pub fn list_apps_blocking(
    record_bytes: &[u8],
    ip_raw: u32,
    port: u16,
    icon_cache_dir: Option<&str>,
) -> Result<ListedDeviceState, i32> {
    clear_last_error();
    let ip = Ipv4Addr::from(ip_raw);
    if !valid_peer(ip, port) {
        return Err(4);
    }
    let key = parse_record(record_bytes)?;
    let peer = SocketAddr::from((ip, port));
    let icon_dir = icon_cache_dir.map(|s| s.to_owned());

    std::thread::Builder::new()
        .stack_size(P6_WORKER_STACK_BYTES)
        .spawn(move || {
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|_| 1)?;
            rt.block_on(Box::pin(async move {
                timeout(Duration::from_secs(35), async {
                    let (mut handle, mut services) = open_rsd_tunnel(peer, key).await?;

                    // 1. Read installed User apps via InstallationProxyClient
                    let mut inst: InstallationProxyClient =
                        services.connect(&mut handle).await.map_err(|e| {
                            set_last_error(format!("instproxy connect: {e}"));
                            13
                        })?;
                    let raw_apps = inst.get_apps(Some("User"), None).await.map_err(|e| {
                        set_last_error(format!("instproxy get_apps: {e}"));
                        13
                    })?;

                    // 2. Read-only provisioning profile inspection via MisagentClient
                    // (Never writes or deletes profiles; explicitly reports `profiles_ok` on failure.)
                    let (profiles, profiles_ok): (Vec<Vec<u8>>, bool) =
                        match services.connect::<MisagentClient>(&mut handle).await {
                            Ok(mut mis) => match mis.copy_all().await {
                                Ok(list) => (list, true),
                                Err(_) => (Vec::new(), false),
                            },
                            Err(_) => (Vec::new(), false),
                        };

                    // 3. Filter to sideloaded / developer-signed apps
                    let mut apps = Vec::new();
                    for (bundle_id, val) in raw_apps {
                        let Some(dict) = val.as_dictionary() else {
                            continue;
                        };
                        let signer = dict
                            .get("SignerIdentity")
                            .and_then(|v| v.as_string())
                            .unwrap_or("")
                            .to_owned();
                        let is_dev_signed = signer.contains("Apple Development")
                            || signer.contains("iPhone Developer")
                            || signer.contains("Apple Distribution")
                            || dict.get("ProfileValidated").and_then(|v| v.as_boolean())
                                == Some(true)
                            || bundle_id.starts_with("org.arca.")
                            || bundle_id == "com.arca.app";
                        if !is_dev_signed {
                            continue;
                        }
                        let name = dict
                            .get("CFBundleDisplayName")
                            .or_else(|| dict.get("CFBundleName"))
                            .and_then(|v| v.as_string())
                            .unwrap_or(&bundle_id)
                            .to_owned();
                        let version = dict
                            .get("CFBundleShortVersionString")
                            .or_else(|| dict.get("CFBundleVersion"))
                            .and_then(|v| v.as_string())
                            .unwrap_or("")
                            .to_owned();
                        let build = dict
                            .get("CFBundleVersion")
                            .and_then(|v| v.as_string())
                            .unwrap_or("")
                            .to_owned();
                        let ents = dict.get("Entitlements").and_then(|v| v.as_dictionary());
                        let mut team_id = ents
                            .and_then(|e| e.get("com.apple.developer.team-identifier"))
                            .and_then(|v| v.as_string())
                            .unwrap_or("")
                            .trim()
                            .to_ascii_uppercase();
                        if team_id.is_empty() {
                            team_id = extract_team_id_from_signer(&signer);
                        }
                        let app_id_prefix = ents
                            .and_then(|e| e.get("application-identifier"))
                            .and_then(|v| v.as_string())
                            .and_then(|s| s.split('.').next())
                            .unwrap_or("")
                            .trim()
                            .to_ascii_uppercase();

                        apps.push(ListedAppInfo {
                            bundle_id,
                            name,
                            version,
                            build,
                            signer,
                            team_id,
                            app_id_prefix,
                            icon_path: None,
                        });
                    }

                    // 4. Fetch real PNG app icons from SpringBoardServicesClient with bounded 8s budget
                    // and version-aware cache invalidation (so updated apps refresh icons automatically).
                    if let Some(dir_str) = icon_dir {
                        let dir_path = Path::new(&dir_str);
                        let _ = std::fs::create_dir_all(dir_path);
                        let mut sbs_opt: Option<SpringBoardServicesClient> = None;
                        let icon_deadline = Instant::now() + Duration::from_secs(8);
                        for app in &mut apps {
                            let safe_bid = sanitize_icon_filename(&app.bundle_id);
                            let dest = dir_path.join(format!("{safe_bid}.png"));
                            let ver_marker = dir_path.join(format!("{safe_bid}.ver"));
                            let current_sig = format!("{}|{}", app.version, app.build);
                            let cached_sig = std::fs::read_to_string(&ver_marker).unwrap_or_default();
                            if dest.is_file() && cached_sig == current_sig {
                                app.icon_path = Some(dest.to_string_lossy().into_owned());
                                continue;
                            }
                            if Instant::now() >= icon_deadline {
                                if dest.is_file() {
                                    app.icon_path = Some(dest.to_string_lossy().into_owned());
                                }
                                continue;
                            }
                            if sbs_opt.is_none() {
                                sbs_opt = timeout(
                                    Duration::from_secs(3),
                                    services.connect::<SpringBoardServicesClient>(&mut handle),
                                )
                                .await
                                .ok()
                                .and_then(Result::ok);
                            }
                            if let Some(sbs) = sbs_opt.as_mut() {
                                if let Ok(Ok(png)) = timeout(
                                    Duration::from_secs(3),
                                    sbs.get_icon_pngdata(app.bundle_id.clone()),
                                )
                                .await
                                {
                                    if png.len() > 32 && std::fs::write(&dest, &png).is_ok() {
                                        let _ = std::fs::write(&ver_marker, &current_sig);
                                        app.icon_path = Some(dest.to_string_lossy().into_owned());
                                        continue;
                                    }
                                }
                            }
                            if dest.is_file() {
                                app.icon_path = Some(dest.to_string_lossy().into_owned());
                            }
                        }
                    }

                    Ok(ListedDeviceState {
                        apps,
                        profiles,
                        profiles_ok,
                    })
                })
                .await
                .unwrap_or(Err(2))
            }))
        })
        .map_err(|_| 1)?
        .join()
        .unwrap_or(Err(1))
}

pub type P6ProgressFn = extern "C" fn(*mut std::ffi::c_void, i32, i32) -> bool;

/// Streams a signed IPA to PublicStaging via AFC and installs/upgrades via InstallationProxy.
/// Return codes:
///   0  = installed/upgraded cleanly
///   1/9/10 = tunnel connect failure before AFC write
///   2  = timeout (unknown device state — caller MUST NOT blindly retry)
///   3  = cancelled cleanly during AFC upload before installd commit
///   18 = cancel requested during installd phase, but iOS already completed installation
///   14 = local IPA read error
///   15 = AFC transfer error
///   16 = installd rejected installation
pub fn install_ipa_blocking(
    record_bytes: &[u8],
    ip_raw: u32,
    port: u16,
    ipa_path: &str,
    is_upgrade: bool,
    ctx_addr: usize,
    progress: P6ProgressFn,
) -> i32 {
    clear_last_error();
    let ip = Ipv4Addr::from(ip_raw);
    if !valid_peer(ip, port) {
        return 4;
    }
    let key = match parse_record(record_bytes) {
        Ok(k) => k,
        Err(c) => return c,
    };
    let meta = match std::fs::metadata(ipa_path) {
        Ok(m) if m.is_file() && m.len() > 0 => m,
        _ => return 14,
    };
    let total_bytes = meta.len();
    let ipa_owned = ipa_path.to_owned();
    let peer = SocketAddr::from((ip, port));

    let joined = std::thread::Builder::new()
        .stack_size(P6_WORKER_STACK_BYTES)
        .spawn(move || {
            let rt = match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(r) => r,
                Err(_) => return 1,
            };
            rt.block_on(Box::pin(async move {
                let res = timeout(Duration::from_secs(300), async {
                    let (mut handle, mut services) = open_rsd_tunnel(peer, key).await?;

                    // 1. Stream IPA into PublicStaging via AFC in 1 MiB chunks & prune stale leftovers (>30 min)
                    let mut afc: AfcClient = services.connect(&mut handle).await.map_err(|e| {
                        set_last_error(format!("afc connect: {e}"));
                        15
                    })?;
                    let _ = afc.mk_dir("PublicStaging").await;
                    let stamp = SystemTime::now()
                        .duration_since(UNIX_EPOCH)
                        .map(|d| d.as_millis())
                        .unwrap_or(0);
                    if let Ok(entries) = afc.list_dir("PublicStaging").await {
                        let stale_cutoff = stamp.saturating_sub(30 * 60 * 1000);
                        for name in entries {
                            if let Some(ts_str) = name
                                .strip_prefix("Arca-")
                                .and_then(|s| s.strip_suffix(".ipa"))
                            {
                                if let Ok(ts) = ts_str.parse::<u128>() {
                                    if ts > 0 && ts < stale_cutoff {
                                        let _ = afc.remove(&format!("PublicStaging/{name}")).await;
                                    }
                                }
                            }
                        }
                    }
                    let remote_path = format!("PublicStaging/Arca-{stamp}.ipa");

                    let mut file = File::open(&ipa_owned).map_err(|e| {
                        set_last_error(format!("open ipa: {e}"));
                        14
                    })?;
                    let mut fd = afc
                        .open(&remote_path, AfcFopenMode::WrOnly)
                        .await
                        .map_err(|e| {
                            set_last_error(format!("afc open: {e}"));
                            15
                        })?;

                    let mut buf = vec![0u8; 1024 * 1024];
                    let mut sent: u64 = 0;
                    let mut last_pct: i32 = -1;
                    loop {
                        let n = match file.read(&mut buf) {
                            Ok(n) => n,
                            Err(e) => {
                                set_last_error(format!("read ipa: {e}"));
                                let _ = fd.close().await;
                                let _ = afc.remove(&remote_path).await;
                                return Err(14);
                            }
                        };
                        if n == 0 {
                            break;
                        }
                        if let Err(e) = fd.write_entire(&buf[..n]).await {
                            set_last_error(format!("afc write: {e}"));
                            let _ = fd.close().await;
                            let _ = afc.remove(&remote_path).await;
                            return Err(15);
                        }
                        sent += n as u64;
                        let pct = ((sent.saturating_mul(100)) / total_bytes).min(100) as i32;
                        if pct != last_pct {
                            last_pct = pct;
                            if !progress(ctx_addr as *mut std::ffi::c_void, 1, pct) {
                                let _ = fd.close().await;
                                let _ = afc.remove(&remote_path).await;
                                return Err(3);
                            }
                        }
                    }
                    if let Err(e) = fd.close().await {
                        set_last_error(format!("afc close: {e}"));
                        let _ = afc.remove(&remote_path).await;
                        return Err(15);
                    }

                    // 2. Install or Upgrade via InstallationProxyClient with live progress callback
                    let mut inst: InstallationProxyClient = match services.connect(&mut handle).await {
                        Ok(c) => c,
                        Err(e) => {
                            set_last_error(format!("instproxy connect: {e}"));
                            let _ = afc.remove(&remote_path).await;
                            return Err(16);
                        }
                    };

                    let cancelled = Arc::new(AtomicBool::new(false));
                    let cb_state = (ctx_addr, progress, cancelled.clone());

                    let install_res = if is_upgrade {
                        inst.upgrade_with_callback(
                            &remote_path,
                            None,
                            |(pct, (c_addr, cb, flag))| async move {
                                let p = (pct as i32).clamp(0, 100);
                                if !cb(c_addr as *mut std::ffi::c_void, 2, p) {
                                    flag.store(true, Ordering::SeqCst);
                                }
                            },
                            cb_state,
                        )
                        .await
                    } else {
                        inst.install_with_callback(
                            &remote_path,
                            None,
                            |(pct, (c_addr, cb, flag))| async move {
                                let p = (pct as i32).clamp(0, 100);
                                if !cb(c_addr as *mut std::ffi::c_void, 2, p) {
                                    flag.store(true, Ordering::SeqCst);
                                }
                            },
                            cb_state,
                        )
                        .await
                    };

                    // Always clean up PublicStaging file after install/upgrade finishes or fails
                    let _ = afc.remove(&remote_path).await;

                    match install_res {
                        Ok(()) => {
                            if cancelled.load(Ordering::SeqCst) {
                                // Honest cancel semantics: iOS installd cannot be rolled back once committed.
                                return Err(18);
                            }
                            Ok::<(), i32>(())
                        }
                        Err(e) => {
                            set_last_error(format!("{e}"));
                            if cancelled.load(Ordering::SeqCst) {
                                return Err(3);
                            }
                            Err(16)
                        }
                    }
                })
                .await;

                match res {
                    Ok(Ok(())) => 0,
                    Ok(Err(code)) => code,
                    Err(_) => 2,
                }
            }))
        });

    match joined {
        Ok(h) => h.join().unwrap_or(1),
        Err(_) => 1,
    }
}

pub fn uninstall_app_blocking(
    record_bytes: &[u8],
    ip_raw: u32,
    port: u16,
    bundle_id: &str,
    ctx_addr: usize,
    progress: P6ProgressFn,
) -> i32 {
    clear_last_error();
    let ip = Ipv4Addr::from(ip_raw);
    if !valid_peer(ip, port) {
        return 4;
    }
    let key = match parse_record(record_bytes) {
        Ok(k) => k,
        Err(c) => return c,
    };
    let bid = bundle_id.to_owned();
    let peer = SocketAddr::from((ip, port));

    let joined = std::thread::Builder::new()
        .stack_size(P6_WORKER_STACK_BYTES)
        .spawn(move || {
            let rt = match tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
            {
                Ok(r) => r,
                Err(_) => return 1,
            };
            rt.block_on(Box::pin(async move {
                let res = timeout(Duration::from_secs(90), async {
                    let (mut handle, mut services) = open_rsd_tunnel(peer, key).await?;
                    let mut inst: InstallationProxyClient =
                        services.connect(&mut handle).await.map_err(|e| {
                            set_last_error(format!("instproxy connect: {e}"));
                            16
                        })?;
                    inst.uninstall_with_callback(
                        bid,
                        None,
                        |(pct, (c_addr, cb))| async move {
                            let _ = cb(c_addr as *mut std::ffi::c_void, 2, (pct as i32).clamp(0, 100));
                        },
                        (ctx_addr, progress),
                    )
                    .await
                    .map_err(|e| {
                        set_last_error(format!("{e}"));
                        16
                    })?;
                    Ok::<(), i32>(())
                })
                .await;
                match res {
                    Ok(Ok(())) => 0,
                    Ok(Err(code)) => code,
                    Err(_) => 2,
                }
            }))
        });

    match joined {
        Ok(h) => h.join().unwrap_or(1),
        Err(_) => 1,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_team_id_from_signer_parses_10_char_suffix() {
        assert_eq!(
            extract_team_id_from_signer("Apple Development: user@example.com (SKMME9E2Y8)"),
            "SKMME9E2Y8"
        );
        assert_eq!(extract_team_id_from_signer("NoTeamHere"), "");
        assert_eq!(extract_team_id_from_signer("Short (123)"), "");
    }

    #[test]
    fn last_error_roundtrip_sanitizes_controls() {
        clear_last_error();
        set_last_error("line1\nline2\tbad".to_string());
        assert_eq!(take_last_error().as_deref(), Some("line1 line2 bad"));
        assert!(take_last_error().is_none());
    }
}
