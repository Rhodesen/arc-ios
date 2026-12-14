use reqwest::{Client, Url};
use reqwest_middleware::{Middleware, Next};
use std::time::Duration;

pub(crate) struct AppleOnly;

#[derive(Debug, thiserror::Error, PartialEq)]
pub(crate) enum Failure {
    #[error("Unapproved destination")]
    Destination,
    #[error("Redirect rejected")]
    Redirect,
    #[error("HTTP 401")]
    Unauthorized,
    #[error("Service unavailable")]
    Unavailable,
    #[error("Transport failed")]
    Transport,
}

pub(crate) fn client() -> Result<Client, reqwest::Error> {
    // reqwest uses rustls-no-provider. Concurrent callers may race to initialize ring.
    if rustls::crypto::CryptoProvider::get_default().is_none() {
        let _ = rustls::crypto::ring::default_provider().install_default();
    }
    Client::builder()
        .https_only(true)
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .http1_title_case_headers()
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(30))
        .build()
}

fn allowed(url: &Url) -> bool {
    url.scheme() == "https"
        && url.username().is_empty()
        && url.password().is_none()
        && url.port_or_known_default() == Some(443)
        && url.fragment().is_none()
        && matches!(
            url.host_str(),
            Some("gsa.apple.com" | "developerservices2.apple.com")
        )
}

fn check_response(response: reqwest::Response) -> Result<reqwest::Response, Failure> {
    crate::bridge::status(response.status().as_u16() as i64);
    match response.status().as_u16() {
        300..=399 => Err(Failure::Redirect),
        503 => Err(Failure::Unavailable),
        401 => Err(Failure::Unauthorized),
        _ => Ok(response),
    }
}

#[async_trait::async_trait]
impl Middleware for AppleOnly {
    async fn handle(
        &self,
        req: reqwest::Request,
        ext: &mut http::Extensions,
        next: Next<'_>,
    ) -> reqwest_middleware::Result<reqwest::Response> {
        use reqwest_middleware::Error;
        if !allowed(req.url())
            || req
                .headers()
                .get_all(http::header::AUTHORIZATION)
                .iter()
                .any(|v| {
                    v.as_bytes()
                        .get(..6)
                        .is_some_and(|p| p.eq_ignore_ascii_case(b"Basic "))
                })
        {
            return Err(Error::middleware(Failure::Destination));
        }
        let response = next
            .run(req, ext)
            .await
            .map_err(|_| Error::middleware(Failure::Transport))?;
        check_response(response).map_err(Error::middleware)
    }
}

// Developer responses sometimes include data alongside an error. Reject them before
// deserializing any account/team information, even if the requested array is present.
pub(crate) fn check_developer_response(
    dict: &plist::Dictionary,
) -> Result<(), crate::SideloadError> {
    match dict
        .get("resultCode")
        .and_then(plist::Value::as_signed_integer)
    {
        Some(0) => Ok(()),
        Some(code) => {
            crate::bridge::status(code);
            Err(crate::SideloadError::DeveloperError(code))
        }
        None => Err(crate::SideloadError::InvalidResponse),
    }
}

pub(crate) fn check_token_status(status: i64) -> Result<(), crate::SideloadError> {
    crate::bridge::status(status);
    match status {
        200 => Ok(()),
        code => Err(crate::SideloadError::TokenRejected(code)),
    }
}
