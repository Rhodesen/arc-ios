use idevice::{
    lockdown::LockdownClient,
    remote_pairing::{
        connect_tls_psk_tunnel_native, RemotePairingClient, RpPairingFile, RpPairingSocket,
    },
    rsd::RsdHandshake,
    tcp::adapter::Adapter,
};
use std::{
    net::{Ipv4Addr, SocketAddr},
    time::Duration,
};
use tokio::{
    net::TcpStream,
    time::{sleep, timeout},
};

/// Accepts only genuine Apple device UDID shapes:
/// - Legacy 40-char hexadecimal UDID
/// - Modern 8-hex + '-' + 16-hex (25-char) UDID
/// Rejects UUIDs (8-4-4-4-12), ECIDs, serial numbers, whitespace, and empty values.
pub fn valid_udid(raw: &str) -> bool {
    let bytes = raw.as_bytes();
    if bytes.len() == 40 {
        return bytes.iter().all(|b| b.is_ascii_hexdigit());
    }
    if bytes.len() == 25 {
        return bytes[8] == b'-'
            && bytes[..8].iter().all(|b| b.is_ascii_hexdigit())
            && bytes[9..].iter().all(|b| b.is_ascii_hexdigit());
    }
    false
}

/// Validates trusted Lockdown UniqueDeviceID and cross-checks RSD Properties when present.
/// Never falls back to RSD UUID, pairing identifier, ECID, or serial number.
pub fn resolve_trusted_udid(
    lockdown_udid: Option<&str>,
    rsd_udid: Option<&str>,
) -> Result<String, i32> {
    let udid = lockdown_udid.filter(|v| valid_udid(v)).ok_or(11)?;
    if let Some(other) = rsd_udid {
        if !valid_udid(other) || !other.eq_ignore_ascii_case(udid) {
            return Err(12);
        }
    }
    Ok(udid.to_string())
}

async fn query_udid(
    peer: SocketAddr,
    mut key: RpPairingFile,
    stage: &mut impl FnMut(i32),
) -> Result<String, i32> {
    stage(1);
    let stream = TcpStream::connect(peer).await.map_err(|e| match e.kind() {
        std::io::ErrorKind::ConnectionRefused => 9,
        std::io::ErrorKind::PermissionDenied => 10,
        _ => 1,
    })?;
    stage(2);
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "Arca Transport Lab");
    let hello = client.attempt_pair_verify().await.map_err(|_| 1)?;
    let version = hello
        .as_dictionary()
        .and_then(|v| v.get("wireProtocolVersion"))
        .and_then(|v| v.as_unsigned_integer());
    if !matches!(version, Some(1..)) {
        return Err(1);
    }
    stage(3);
    if !key.is_paired() {
        return Err(5);
    }
    client.validate_pairing(&mut key).await.map_err(|_| 1)?;
    stage(4);
    let port = client.create_tcp_listener().await.map_err(|_| 1)?;
    if port <= 1023 || port == 62078 {
        return Err(1);
    }
    stage(5);
    let data = TcpStream::connect((peer.ip(), port)).await.map_err(|_| 1)?;
    stage(6);
    let link = connect_tls_psk_tunnel_native(data, client.encryption_key())
        .await
        .map_err(|_| 1)?;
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
    stage(7);
    let stream = handle.connect(rsd).await.map_err(|_| 1)?;
    let mut services = RsdHandshake::new(stream).await.map_err(|_| 1)?;
    let rsd_udid = services
        .properties
        .get("UniqueDeviceID")
        .and_then(|v| v.as_string())
        .map(str::to_owned);
    stage(8);
    let mut service: LockdownClient = services.connect(&mut handle).await.map_err(|_| 1)?;
    stage(9);
    let version_val = service
        .get_value(Some("ProductVersion"), None)
        .await
        .map_err(|_| 1)?;
    if version_val
        .as_string()
        .is_none_or(|v| v.len() > 32 || !v.split('.').all(|n| n.parse::<u16>().is_ok()))
    {
        return Err(1);
    }
    let udid_val = service
        .get_value(Some("UniqueDeviceID"), None)
        .await
        .map_err(|_| 11)?;
    let udid = resolve_trusted_udid(udid_val.as_string(), rsd_udid.as_deref())?;
    stage(10);
    Ok(udid)
}

/// Runs D13 trusted device UDID lookup on an 8 MiB scoped worker thread.
/// Writes NUL-terminated UDID into out_buf on return code 0; clears out_buf otherwise.
pub unsafe fn arca_rp_udid_impl(
    bytes: *const u8,
    len: usize,
    ip: u32,
    port: u16,
    ctx: *mut std::ffi::c_void,
    notify: super::Notify,
    out_buf: *mut u8,
    out_cap: usize,
) -> i32 {
    if out_buf.is_null() || out_cap < 64 {
        return 4;
    }
    unsafe {
        *out_buf = 0;
    }
    if !super::allowed(ip.into(), port) || len == 0 || len > 131072 || bytes.is_null() {
        return 4;
    }
    let input = unsafe { std::slice::from_raw_parts(bytes, len) };
    let key = match super::credential(input) {
        Ok(v) if v.is_paired() => v,
        _ => return 5,
    };
    let token = ctx as usize;
    let peer = SocketAddr::new(Ipv4Addr::from(ip).into(), port);
    let work = move || -> Result<String, i32> {
        let live = || notify(token as *mut _, 0);
        if !live() {
            return Err(3);
        }
        let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        else {
            return Err(6);
        };
        runtime.block_on(async {
            let mut report = |step| {
                notify(token as *mut _, step);
            };
            let run = Box::pin(query_udid(peer, key, &mut report));
            let cancelled = async {
                while live() {
                    sleep(Duration::from_millis(100)).await;
                }
            };
            tokio::select! {
                biased;
                _ = cancelled => Err(3),
                result = timeout(Duration::from_secs(24), run) => match result {
                    Ok(Ok(udid)) => Ok(udid),
                    Ok(Err(code)) => Err(code),
                    Err(_) => Err(2),
                }
            }
        })
    };
    let outcome = std::panic::catch_unwind(|| {
        std::thread::scope(|scope| {
            std::thread::Builder::new()
                .stack_size(8 * 1024 * 1024)
                .spawn_scoped(scope, work)
                .map(|handle| handle.join().unwrap_or(Err(6)))
                .unwrap_or(Err(6))
        })
    })
    .unwrap_or(Err(6));

    match outcome {
        Ok(udid) => {
            let raw = udid.as_bytes();
            if raw.len() + 1 > out_cap {
                return 4;
            }
            unsafe {
                std::ptr::copy_nonoverlapping(raw.as_ptr(), out_buf, raw.len());
                *out_buf.add(raw.len()) = 0;
            }
            0
        }
        Err(code) => code,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn udid_format_rejects_non_udid_identifiers() {
        // Valid synthetic modern (8-16) and legacy (40 hex) UDIDs
        assert!(valid_udid("00008110-001A2B3C4D5E6F78"));
        assert!(valid_udid("00008110-001a2b3c4d5e6f78"));
        assert!(valid_udid("0123456789abcdef0123456789ABCDEF01234567"));

        // Invalid: UUID (pairing identifier / RSD UUID), ECID, serial number, empty, whitespace
        assert!(!valid_udid("12345678-1234-1234-1234-1234567890AB"));
        assert!(!valid_udid("0x001A2B3C4D5E6F78"));
        assert!(!valid_udid("001A2B3C4D5E6F78"));
        assert!(!valid_udid("1234567890123456"));
        assert!(!valid_udid("F2LZN123ABCD"));
        assert!(!valid_udid(""));
        assert!(!valid_udid(" 00008110-001A2B3C4D5E6F78"));
        assert!(!valid_udid("00008110-001A2B3C4D5E6F78 "));
        assert!(!valid_udid("00008110-001A2B3C4D5E6F7G"));
    }

    #[test]
    fn trusted_udid_cross_check() {
        let u1 = "00008110-001A2B3C4D5E6F78";
        let u1_lower = "00008110-001a2b3c4d5e6f78";
        let u2 = "00008110-001A2B3C4D5E6F79";

        assert_eq!(resolve_trusted_udid(Some(u1), None), Ok(u1.to_string()));
        assert_eq!(
            resolve_trusted_udid(Some(u1), Some(u1_lower)),
            Ok(u1.to_string())
        );
        assert_eq!(resolve_trusted_udid(None, Some(u1)), Err(11));
        assert_eq!(
            resolve_trusted_udid(Some("12345678-1234-1234-1234-1234567890AB"), None),
            Err(11)
        );
        assert_eq!(resolve_trusted_udid(Some(u1), Some(u2)), Err(12));
        assert_eq!(
            resolve_trusted_udid(Some(u1), Some("F2LZN123ABCD")),
            Err(12)
        );
    }

    #[test]
    fn udid_ffi_rejects_bad_inputs_and_handles_small_stack_eof() {
        use std::{io::Read, net::TcpListener};
        extern "C" fn notify(_: *mut std::ffi::c_void, _: i32) -> bool {
            true
        }
        let mut out = [0u8; 64];
        // Broken pairing record must fail with 5 before transport
        let broken = b"broken";
        let rc = unsafe {
            arca_rp_udid_impl(
                broken.as_ptr(),
                broken.len(),
                u32::from(Ipv4Addr::LOCALHOST),
                49152,
                std::ptr::null_mut(),
                notify,
                out.as_mut_ptr(),
                out.len(),
            )
        };
        assert_eq!(rc, 5);
        assert_eq!(out[0], 0);

        // Invalid public IP / port 62078 rejected with 4
        let fixture = RpPairingFile::generate("fixture").to_bytes();
        let rc_bad_ip = unsafe {
            arca_rp_udid_impl(
                fixture.as_ptr(),
                fixture.len(),
                u32::from(Ipv4Addr::new(192, 0, 2, 1)),
                49152,
                std::ptr::null_mut(),
                notify,
                out.as_mut_ptr(),
                out.len(),
            )
        };
        assert_eq!(rc_bad_ip, 4);

        let rc_bad_port = unsafe {
            arca_rp_udid_impl(
                fixture.as_ptr(),
                fixture.len(),
                u32::from(Ipv4Addr::LOCALHOST),
                62078,
                std::ptr::null_mut(),
                notify,
                out.as_mut_ptr(),
                out.len(),
            )
        };
        assert_eq!(rc_bad_port, 4);

        // Serialized pairing fixture against immediate-EOF local listener on a 512 KiB caller stack
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = server.local_addr().unwrap().port();
        let handle = std::thread::Builder::new()
            .stack_size(512 * 1024)
            .spawn(move || {
                let mut buf = [0u8; 64];
                let code = unsafe {
                    arca_rp_udid_impl(
                        fixture.as_ptr(),
                        fixture.len(),
                        u32::from(Ipv4Addr::LOCALHOST),
                        port,
                        std::ptr::null_mut(),
                        notify,
                        buf.as_mut_ptr(),
                        buf.len(),
                    )
                };
                assert_eq!(code, 1);
                assert_eq!(buf[0], 0);
            })
            .unwrap();
        let (mut conn, _) = server.accept().unwrap();
        let mut header = [0u8; 11];
        conn.read_exact(&mut header).unwrap();
        assert_eq!(&header[..9], b"RPPairing");
        drop(conn);
        handle.join().unwrap();
    }
}
