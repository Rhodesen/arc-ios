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
                probe(addr, RpPairingFile::generate("fixture"), &mut report)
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

async fn probe(
    peer: SocketAddr,
    mut key: RpPairingFile,
    stage: &mut impl FnMut(i32),
) -> Result<(), i32> {
    stage(1);
    let stream = TcpStream::connect(peer).await.map_err(|_| 1)?;
    stage(2);
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "Arca");
    client.attempt_pair_verify().await.map_err(|_| 1)?;
    stage(3);
    // Explicit verification only. The general connect() falls back to pair setup.
    client.validate_pairing(&mut key).await.map_err(|_| 1)?;
    drop(key);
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

type Notify = extern "C" fn(*mut std::ffi::c_void, i32) -> bool;
/// Safety: caller retains a readable buffer and opaque context until synchronous return.
/// No borrowed memory, identifiers or library errors are returned through the callback.
#[no_mangle]
pub unsafe extern "C" fn arca_probe(
    bytes: *const u8,
    len: usize,
    ip: u32,
    port: u16,
    ctx: *mut std::ffi::c_void,
    notify: Notify,
) -> i32 {
    if bytes.is_null() || len == 0 || len > 131072 || !allowed(ip.into(), port) {
        return 4;
    }
    std::panic::catch_unwind(||{
        let key=match credential(unsafe{std::slice::from_raw_parts(bytes,len)}) { Ok(v)=>v,Err(_)=>return 5 };
        if !notify(ctx,0){return 3}
        let Ok(runtime)=tokio::runtime::Builder::new_current_thread().enable_all().build() else{return 6};
        runtime.block_on(async {
            let mut report=|step|{notify(ctx,step);};
            let run=probe(SocketAddr::new(Ipv4Addr::from(ip).into(),port),key,&mut report);
            tokio::select! {
                biased;
                _=async { loop {sleep(Duration::from_millis(100)).await; if !notify(ctx,0){break} } }=>3,
                result=timeout(Duration::from_secs(24),run)=>match result {Ok(Ok(()))=>0,Ok(Err(code))=>code,Err(_)=>2}
            }
        })
    }).unwrap_or(6)
}
