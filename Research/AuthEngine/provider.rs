// Separate, cookie-free transport. No account or developer session input.
use crate::anisette::AnisetteClientInfo;
use futures_util::{SinkExt, StreamExt};
use reqwest::{Client, Url};
use rootcause::prelude::*;
use serde_json::Value;
use std::time::Duration;
use tokio_tungstenite::{
    connect_async_with_config,
    tungstenite::{Message, protocol::WebSocketConfig},
};

pub fn origin(s: &str) -> Result<String, Report> {
    let u = Url::parse(s)?;
    let host = u.host_str().ok_or_else(|| report!("host"))?;
    if u.scheme() != "https"
        || u.domain().is_none()
        || !host.contains('.')
        || host.ends_with('.')
        || host.ends_with(".apple.com")
        || host == "apple.com"
        || !u.username().is_empty()
        || u.password().is_some()
        || u.query().is_some()
        || u.fragment().is_some()
        || s.strip_suffix('/').unwrap_or(s) != u.origin().ascii_serialization()
    {
        bail!("HTTPS origin required")
    }
    Ok(u.origin().ascii_serialization())
}

pub fn audit(body: &str, ws: bool) -> bool {
    let Ok(Value::Object(obj)) = serde_json::from_str(body) else {
        return false;
    };
    let exact = |keys: &[&str]| {
        obj.len() == keys.len()
            && keys.iter().all(|k| {
                obj.get(*k)
                    .and_then(Value::as_str)
                    .is_some_and(|v| !v.is_empty() && v.len() <= 65536)
            })
    };
    if ws {
        exact(&["identifier"]) || exact(&["spim"]) || exact(&["ptm", "tk"])
    } else {
        exact(&["identifier", "adi_pb"])
    }
}

fn request(client: &Client, base: &str, body: Option<String>) -> Result<reqwest::Request, Report> {
    let base = origin(base)?;
    let req = match body {
        None => client.get(format!("{base}/v3/client_info")),
        Some(data) if audit(&data, false) => client
            .post(format!("{base}/v3/get_headers"))
            .header("Content-Type", "application/json")
            .body(data),
        _ => bail!("provider contract"),
    };
    Ok(req.build()?)
}
pub(crate) async fn fetch<T: serde::de::DeserializeOwned>(
    client: &Client,
    base: &str,
    body: Option<String>,
) -> Result<T, Report> {
    let req = request(client, base, body)?;
    let mut response = client.execute(req).await?;
    if response.status().as_u16() != 200 {
        crate::bridge::status(response.status().as_u16() as i64);
        bail!("provider HTTP")
    }
    let mut buf = Vec::new();
    while let Some(chunk) = response.chunk().await? {
        if buf.len() + chunk.len() > 131072 {
            bail!("response size")
        }
        buf.extend_from_slice(&chunk);
    }
    Ok(serde_json::from_slice(&buf)?)
}

pub async fn info(client: &Client, base: &str) -> Result<AnisetteClientInfo, Report> {
    let v: AnisetteClientInfo = fetch(client, base, None).await?;
    if !v.client_info.contains("Mac")
        || [&v.client_info, &v.user_agent]
            .iter()
            .any(|s| s.is_empty() || s.len() > 1024 || !s.bytes().all(|b| matches!(b, 32..=126)))
    {
        bail!("provider metadata")
    }
    Ok(v)
}

pub struct Socket(
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>,
);
impl Socket {
    pub async fn connect(base: &str) -> Result<Self, Report> {
        let url = format!(
            "{}/v3/provisioning_session",
            origin(base)?.replacen("https:", "wss:", 1)
        );
        let config = WebSocketConfig::default()
            .max_message_size(Some(131072))
            .max_frame_size(Some(131072));
        let (sock, _) = tokio::time::timeout(
            Duration::from_secs(12),
            connect_async_with_config(url, Some(config), false),
        )
        .await??;
        Ok(Self(sock))
    }
    pub async fn next_text(&mut self) -> Result<String, Report> {
        loop {
            match self.0.next().await {
                Some(Ok(Message::Text(s))) => return Ok(s.to_string()),
                Some(Ok(Message::Ping(_) | Message::Pong(_))) => continue,
                _ => bail!("socket closed"),
            }
        }
    }
    pub async fn send_text(&mut self, s: String) -> Result<(), Report> {
        if !audit(&s, true) {
            bail!("socket contract")
        }
        self.0.send(Message::Text(s.into())).await?;
        Ok(())
    }
}
#[cfg(test)]
#[test]
fn inspect_built_requests() {
    let client = crate::policy::client().unwrap();
    for body in [
        None,
        Some(r#"{"identifier":"example","adi_pb":"fixture"}"#.to_owned()),
    ] {
        let r = request(&client, "https://example.org", body.clone()).unwrap();
        assert_eq!(r.url().host_str(), Some("example.org"));
        assert!(r.headers().keys().all(|h| h == "content-type"));
        assert_eq!(
            r.body().and_then(|b| b.as_bytes()),
            body.as_deref().map(str::as_bytes)
        );
        assert!(r.url().query().is_none());
    }
}
