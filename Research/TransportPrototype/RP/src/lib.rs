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

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_before_transport() {
        assert!(credential(b"broken").is_err());
        assert!(credential(&vec![0; 131073]).is_err());
        let mut record = RpPairingFile::generate("fixture");
        assert!(credential(&record.to_bytes()).is_ok());
        record.e_public_key = RpPairingFile::generate("other").e_public_key;
        assert!(credential(&record.to_bytes()).is_err());
        assert!(!allowed(Ipv4Addr::UNSPECIFIED, 49152));
        assert!(!allowed(Ipv4Addr::new(192, 0, 2, 1), 49152));
        assert!(!allowed(Ipv4Addr::LOCALHOST, 62078));
    }
    #[test]
    fn route_requires_a_real_handshake_shape_without_sending_credentials() {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                for (reply, expected) in [
                    (
                        r#"{"response":{"_1":{"handshake":{"_0":{"wireProtocolVersion":19}}}}}"#,
                        Ok(()),
                    ),
                    (r#"{"response":{"_1":{"handshake":{"_0":{}}}}}"#, Err(1)),
                    ("{}", Err(1)),
                ] {
                    use tokio::io::{AsyncReadExt, AsyncWriteExt};
                    let server = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
                    let addr = server.local_addr().unwrap();
                    let task = async {
                        let (mut conn, _) = server.accept().await.unwrap();
                        let mut tag = [0; 9];
                        conn.read_exact(&mut tag).await.unwrap();
                        assert_eq!(&tag, b"RPPairing");
                        let mut packet = vec![0; conn.read_u16().await.unwrap() as usize];
                        conn.read_exact(&mut packet).await.unwrap();
                        let text = String::from_utf8(packet).unwrap();
                        assert!(
                            text.contains("attemptPairVerify") && !text.contains("private_key")
                        );
                        conn.write_all(&tag).await.unwrap();
                        conn.write_u16(reply.len() as u16).await.unwrap();
                        conn.write_all(reply.as_bytes()).await.unwrap();
                        assert_eq!(conn.read(&mut tag).await.unwrap(), 0);
                    };
                    let mut steps = vec![];
                    let mut report = |s| steps.push(s);
                    let (_, result) = tokio::join!(task, probe(addr, Mode::Route, &mut report));
                    assert_eq!(result, expected);
                    assert_eq!(steps, [1, 2]);
                }
            });
    }
    #[test]
    fn small_caller_stack_supports_all_three_modes_without_implicit_writes() {
        use std::{io::Read, net::TcpListener};
        extern "C" fn notify(_: *mut std::ffi::c_void, _: i32) -> bool {
            true
        }
        extern "C" fn store(_: *mut std::ffi::c_void, _: *const u8, _: usize) -> bool {
            WRITES.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            false
        }
        static WRITES: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let server = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = server.local_addr().unwrap().port();
        let fixture = RpPairingFile::generate("fixture").to_bytes();
        let calls = std::thread::Builder::new()
            .stack_size(512 * 1024)
            .spawn(move || {
                for mode in [0, 1, 2] {
                    let input = if mode == 1 { fixture.as_slice() } else { &[] };
                    let result = unsafe {
                        arca_probe(
                            mode,
                            input.as_ptr(),
                            input.len(),
                            u32::from(Ipv4Addr::LOCALHOST),
                            port,
                            std::ptr::null_mut(),
                            notify,
                            store,
                        )
                    };
                    assert_eq!(result, 1);
                }
            })
            .unwrap();
        for _ in 0..3 {
            let (mut socket, _) = server.accept().unwrap();
            let mut header = [0; 11];
            socket.read_exact(&mut header).unwrap();
            assert_eq!(&header[..9], b"RPPairing");
        }
        calls.join().unwrap();
        assert_eq!(WRITES.load(std::sync::atomic::Ordering::SeqCst), 0);
    }

    #[test]
    fn eof_cannot_authenticate() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let server = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = server.local_addr().unwrap();
            let mut steps = vec![];
            let mut report = |step| steps.push(step);
            let task = async {
                use tokio::io::AsyncReadExt;
                let (mut stream, _) = server.accept().await.unwrap();
                let mut magic = [0; 9];
                stream.read_exact(&mut magic).await.unwrap();
                assert_eq!(&magic, b"RPPairing");
            };
            let (_, result) = tokio::join!(
                task,
                probe(
                    addr,
                    Mode::Read(RpPairingFile::generate("fixture")),
                    &mut report
                )
            );
            assert!(result.is_err());
            assert_eq!(steps, [1, 2]);
        });
    }
}

fn allowed(ip: Ipv4Addr, port: u16) -> bool {
    (ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || (ip.octets()[0] == 100 && (64..128).contains(&ip.octets()[1])))
        && port > 1023
        && port != 62078
}
fn credential(bytes: &[u8]) -> Result<RpPairingFile, ()> {
    if bytes.len() > 131072 {
        return Err(());
    }
    let key = RpPairingFile::from_bytes(bytes).map_err(|_| ())?;
    if key.identifier.trim().is_empty()
        || key.identifier.len() > 256
        || key.e_private_key.verifying_key() != key.e_public_key
    {
        return Err(());
    }
    Ok(key)
}

type Notify = extern "C" fn(*mut std::ffi::c_void, i32) -> bool;
type Store = extern "C" fn(*mut std::ffi::c_void, *const u8, usize) -> bool;
enum Mode {
    Route,
    Read(RpPairingFile),
    Create(usize, Store),
}

async fn probe(peer: SocketAddr, mode: Mode, stage: &mut impl FnMut(i32)) -> Result<(), i32> {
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
    match mode {
        Mode::Route => return Ok(()),
        Mode::Create(ctx, save) => {
            stage(11);
            // The iOS consent path is handled by the upstream implementation.
            // Stop if a different device requests interactive PIN pairing.
            let mut record = RpPairingFile::generate("Arca Transport Lab");
            let pin = tokio::sync::Notify::new();
            tokio::select! {
                result=client.pair(&mut record, || async {
                    pin.notify_one();
                    std::future::pending::<String>().await
                })=>result.map_err(|_|1)?,
                _=pin.notified()=>return Err(7),
            }
            client.paired_peer_device().map_err(|_| 1)?;
            if !record.is_paired() {
                return Err(1);
            }
            stage(12);
            let mut data = record.to_bytes();
            let stored = save(ctx as *mut _, data.as_ptr(), data.len());
            data.fill(0);
            return if stored { Ok(()) } else { Err(8) };
        }
        Mode::Read(mut key) => {
            stage(3);
            if !key.is_paired() {
                return Err(5);
            }
            client.validate_pairing(&mut key).await.map_err(|_| 1)?;
        }
    }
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
    stage(8);
    let mut service: LockdownClient = services.connect(&mut handle).await.map_err(|_| 1)?;
    stage(9);
    let value = service
        .get_value(Some("ProductVersion"), None)
        .await
        .map_err(|_| 1)?;
    if value
        .as_string()
        .is_none_or(|v| v.len() > 32 || !v.split('.').all(|n| n.parse::<u16>().is_ok()))
    {
        return Err(1);
    }
    stage(10);
    Ok(())
}

// Keep the large protocol futures off dispatch queues' small stacks.
// The caller owns context and input until the scoped worker has joined.
#[no_mangle]
pub unsafe extern "C" fn arca_probe(
    action: u8,
    bytes: *const u8,
    len: usize,
    ip: u32,
    port: u16,
    ctx: *mut std::ffi::c_void,
    notify: Notify,
    save: Store,
) -> i32 {
    if !allowed(ip.into(), port) || len > 131072 {
        return 4;
    }
    let input = match action {
        0 | 2 if len == 0 => &[][..],
        1 if !bytes.is_null() && len > 0 => unsafe { std::slice::from_raw_parts(bytes, len) },
        _ => return 5,
    };
    let token = ctx as usize;
    let peer = SocketAddr::new(Ipv4Addr::from(ip).into(), port);
    let work = move || {
        let mode = match action {
            0 => Mode::Route,
            2 => Mode::Create(token, save),
            _ => match credential(input) {
                Ok(v) => Mode::Read(v),
                Err(_) => return 5,
            },
        };
        let seconds = match action {
            0 => 6,
            2 => 60,
            _ => 24,
        };
        let live = || notify(token as *mut _, 0);
        if !live() {
            return 3;
        }
        let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        else {
            return 6;
        };
        runtime.block_on(async {
            let mut report = |step| {
                notify(token as *mut _, step);
            };
            let run = Box::pin(probe(peer, mode, &mut report));
            let cancelled = async {
                while live() {
                    sleep(Duration::from_millis(100)).await;
                }
            };
            tokio::select! {
                biased;
                _ = cancelled => 3,
                result = timeout(Duration::from_secs(seconds), run) => match result {
                    Ok(Ok(())) => 0,
                    Ok(Err(code)) => code,
                    Err(_) => 2,
                }
            }
        })
    };
    std::panic::catch_unwind(|| {
        std::thread::scope(|scope| {
            std::thread::Builder::new()
                .stack_size(8 * 1024 * 1024)
                .spawn_scoped(scope, work)
                .map(|handle| handle.join().unwrap_or(6))
                .unwrap_or(6)
        })
    })
    .unwrap_or(6)
}
