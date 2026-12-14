// Only the typed device bridge is exported. Never pass raw upstream errors through it.
#![allow(dead_code)]
mod anisette;
mod auth;
mod policy;
mod util {
    pub mod callbacks;
    pub mod plist;
}
mod dev {
    pub mod developer_session;
    pub mod device_type;
    pub mod teams;
}

// Only adapters audited inside this crate may implement this trait. No blanket impl.
trait ApprovedProvider: anisette::AnisetteProvider + Send + Sync + 'static {}

#[derive(Debug, thiserror::Error)]
enum SideloadError {
    #[error("Malformed developer response")]
    InvalidResponse,
    #[error("Apple token error {0}")]
    TokenRejected(i64),
    #[error("Apple authentication error {0}")]
    AuthWithMessage(i64, String),
    #[error("Apple developer service error {0}")]
    DeveloperError(i64),
}

#[cfg(test)]
mod tests;
mod bridge;
mod provider;
