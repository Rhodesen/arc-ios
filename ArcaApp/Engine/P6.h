// Arca P06 Device Install / Installed Apps / Renewal + 2FA SMS C FFI Declarations
// Appended to Combined.h during ArcaApp integrated builds (frozen cores untouched).

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// 2FA challenge metadata (masked trusted phone numbers + active mode); free with arca_free.
char *arca_auth_2fa_info(void);

// Sends a 2FA action: 6-digit code, "sms:<id>", "device", or "resend". Returns 1 if accepted.
int32_t arca_auth_2fa_action(const char *action);

// Queries installed user apps, real provisioning profiles (base64), and caches real SpringBoard PNG icons
// over a single reused D13 CDTunnel + RSD session. Caller must free returned JSON string with arca_free.
char *arca_p6_list_apps(
    const uint8_t *record_bytes,
    size_t record_len,
    uint32_t ip,
    uint16_t port,
    const char *icon_cache_dir
);

// Streams a verified IPA into PublicStaging via AFC and installs/upgrades via InstallationProxy.
// progress(ctx, phase, percent): phase 1 = AFC upload (0..100), phase 2 = installd (0..100).
// Returning false from progress requests cancellation. Returns 0 on success.
int32_t arca_p6_install(
    const uint8_t *record_bytes,
    size_t record_len,
    uint32_t ip,
    uint16_t port,
    const char *ipa_path,
    uint8_t is_upgrade,
    void *ctx,
    bool (*progress)(void *, int32_t, int32_t)
);

// Uninstalls a user app by bundle identifier via InstallationProxy. Returns 0 on success.
int32_t arca_p6_uninstall(
    const uint8_t *record_bytes,
    size_t record_len,
    uint32_t ip,
    uint16_t port,
    const char *bundle_id,
    void *ctx,
    bool (*progress)(void *, int32_t, int32_t)
);

// Installs a fresh `.mobileprovision` via MisagentClient (fast profile-only renewal for same-Apple-ID apps).
int32_t arca_p6_install_profile(
    const uint8_t *record_bytes,
    size_t record_len,
    uint32_t ip,
    uint16_t port,
    const uint8_t *profile_bytes,
    size_t profile_len
);

// Atomically installs a batch of `.mobileprovision` profiles and removes superseded UUIDs
// over ONE single RSD + MisagentClient tunnel. payload_json: {"install":[b64,...],"remove":[uuid,...]}
int32_t arca_p6_replace_profiles(
    const uint8_t *record_bytes,
    size_t record_len,
    uint32_t ip,
    uint16_t port,
    const char *payload_json
);

// Returns and clears the most recent native installd/AFC/misagent error description (or NULL).
// Caller must free non-NULL result with arca_free.
char *arca_p6_last_error(void);
