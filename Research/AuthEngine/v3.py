"""Reuse pinned MIT V3 state machine. Exclude upstream storage, proxy, defaults and resync."""
def generate(read,write):
    s=read("anisette/remote_v3/mod.rs")
    imports=s[s.index("use std::sync"):s.index("use crate::util::storage")]
    imports='\n'.join(l for l in imports.splitlines() if not any(x in l for x in ["ClientBuilder","CONTENT_TYPE","websocket","remote_v3"]))
    imports=imports.replace("use reqwest::{\n};","use reqwest::header::{HeaderMap, HeaderValue};")
    prefix=imports+"""
    #[derive(Clone,serde::Serialize,Deserialize,Default)]
    pub struct Record {
        pub identifier: Option<[u8;16]>,
        pub adi_pb: Option<Vec<u8>>,
    }
    struct State {keychain_identifier:[u8;16],adi_pb:Option<Vec<u8>>}
    impl State {
        fn get_md_lu(&self)->[u8;32] {
            use sha2::Digest;
            sha2::Sha256::digest(self.keychain_identifier).into()
        }
        fn get_device_id(&self)->String {uuid::Uuid::from_bytes(self.keychain_identifier).to_string()}
    }
    pub type Shared=Arc<std::sync::Mutex<Record>>;
    pub struct MacProvider {
        pub record:Shared, pub url:String, pub client:reqwest::Client, pub info:AnisetteClientInfo
    }
    impl crate::ApprovedProvider for MacProvider {}
    #[async_trait::async_trait]
    impl AnisetteProvider for MacProvider {
        async fn get_client_info(&self)->Result<AnisetteClientInfo,Report>{Ok(self.info.clone())}
        fn reset_anisette_state(&self)->Result<bool,Report>{bail!("new registration requires consent")}
        async fn provision(&mut self,gs:&Arc<GrandSlam>,force:bool)->Result<(),Report>{
            if force{bail!("registration expired")}
            let mut state=State{keychain_identifier:rand::random(),adi_pb:None};
            crate::bridge::provider_begin();
            tokio::time::timeout(std::time::Duration::from_secs(45),Self::register(&mut state,gs,&self.url)).await??;
            crate::bridge::provider_end();
            *self.record.lock().unwrap()=Record{identifier:Some(state.keychain_identifier),adi_pb:state.adi_pb};
            Ok(())
        }
        async fn get_anisette_data(&self)->Result<AnisetteDataResponse,Report>{
            let record=self.record.lock().unwrap().clone();
            let (Some(id),Some(ref blob))=(record.identifier,record.adi_pb) else{return Ok(AnisetteDataResponse::NeedsProvisioning)};
            let state=State{keychain_identifier:id,adi_pb:None};
            let client_info=&self.info;
            let body=serde_json::json!({"identifier":BASE64_STANDARD.encode(id),"adi_pb":BASE64_STANDARD.encode(blob)});
            crate::bridge::provider_begin();
            let headers:AnisetteHeaders=crate::provider::fetch(&self.client,&self.url,Some(body.to_string())).await?;
            if matches!(&headers,AnisetteHeaders::Headers{..}) {crate::bridge::provider_end();}
    """
    match=s[s.index("        match headers {"):s.index("    async fn get_state(")].replace(".attach(message)","")
    reg=s[s.index("    async fn provisioning_headers"):s.index("        let websocket_url")].replace("AnisetteState","State").replace("async fn provision(","async fn register(").replace("        proxy_url: Option<&str>,","")
    body=s[s.index("            let provision_msg:"):]
    body=body.replace(".attach(message)","").replace("ws.close().await?;","").replace("break;","return Ok(());").replace("        Ok(())","        bail!(\"invalid provisioning sequence\")")
    body=body.replace("match provision_msg {", """if !matches!((step,&provision_msg),
            (0,ProvisioningMessage::GiveIdentifier)|(1,ProvisioningMessage::GiveStartProvisioningData)|
            (2,ProvisioningMessage::GiveEndProvisioningData{..})|(3,ProvisioningMessage::ProvisioningSuccess{..})){
                bail!("provider protocol")
            }
            match provision_msg {""")
    write("anisette/mac.rs",prefix+match+"}\nimpl MacProvider {\n"+reg+"""
        let mut ws=crate::provider::Socket::connect(url).await?;
        for step in 0..4 {
            let text=ws.next_text().await?;
    """+body)
