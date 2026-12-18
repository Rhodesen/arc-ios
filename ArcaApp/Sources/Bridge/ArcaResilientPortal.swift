#if ARCA_REAL_ENGINE
import Foundation

/// Resilient wrapper over frozen `Portal` (`DeveloperAPI`) that automatically fails over to
/// healthy vetted HTTPS Anisette V3 servers when the session's bound Anisette server is offline,
/// timing out, or failing header generation — WITHOUT signing the user out, asking for password,
/// or repeating 2FA.
///
/// Safety invariants:
/// - Only fails over on `.providerInfo` / `.anisette` (strictly BEFORE any request reaches Apple)
///   or `.timeout` on readonly calls — NEVER double-submits an unknown Apple write!
/// - Never persists an incomplete `record` to Keychain; Keychain is updated atomically ONLY after
///   the new healthy Anisette server completes provisioning and returns a valid `record`.
final class ArcaResilientPortal: DeveloperAPI {
    private let lock = NSLock()
    private var currentPortal: Portal
    private var currentOrigin: String
    private var currentSaved: Dict
    private var remainingOrigins: [String]
    private let onOriginFailed: (String) -> Void
    private let onSessionMigrated: (Dict, String) -> Void

    init(
        saved: Dict,
        candidateOrigins: [String],
        preferImmediateMigration: Bool = false,
        onOriginFailed: @escaping (String) -> Void,
        onSessionMigrated: @escaping (Dict, String) -> Void
    ) {
        let initialOrigin = (saved["origin"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var queue: [String] = []
        var seen = Set<String>()

        if !preferImmediateMigration, !initialOrigin.isEmpty {
            queue.append(initialOrigin)
            seen.insert(initialOrigin)
        }
        for orig in candidateOrigins {
            let clean = orig.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, seen.insert(clean).inserted {
                queue.append(clean)
            }
        }
        if preferImmediateMigration, !initialOrigin.isEmpty, seen.insert(initialOrigin).inserted {
            queue.append(initialOrigin)
        }

        let firstOrigin = queue.first ?? initialOrigin
        let rest = Array(queue.dropFirst().prefix(4))

        let firstSaved: Dict
        if firstOrigin == initialOrigin {
            firstSaved = saved
        } else {
            firstSaved = Self.makeMigratedSaved(from: saved, newOrigin: firstOrigin)
            Portal.invalidateSession()
        }

        self.currentOrigin = firstOrigin
        self.currentSaved = firstSaved
        self.remainingOrigins = rest
        self.onOriginFailed = onOriginFailed
        self.onSessionMigrated = onSessionMigrated
        self.currentPortal = Portal(saved: firstSaved) { updated in
            onSessionMigrated(updated, firstOrigin)
        }
    }

    var metrics: PortalMetrics {
        lock.lock()
        let p = currentPortal
        lock.unlock()
        return p.metrics
    }

    var accountFingerprint: String {
        lock.lock()
        let p = currentPortal
        lock.unlock()
        return p.accountFingerprint
    }

    func call(_ op: String, _ team: String, _ args: Dict, _ consent: Bool) throws -> Dict {
        while true {
            lock.lock()
            let portal = currentPortal
            let origin = currentOrigin
            lock.unlock()

            do {
                return try portal.call(op, team, args, consent)
            } catch let err as PortalError {
                let isAnisetteFailureBeforeApple = (err.stage == .providerInfo || err.stage == .anisette)
                let isReadonlyTimeout = (err.readonly && err.stage == .timeout)
                guard isAnisetteFailureBeforeApple || isReadonlyTimeout else {
                    throw err
                }

                onOriginFailed(origin)

                lock.lock()
                guard let nextOrigin = remainingOrigins.first else {
                    lock.unlock()
                    throw err
                }
                remainingOrigins.removeFirst()
                let migrated = Self.makeMigratedSaved(from: currentSaved, newOrigin: nextOrigin)
                let migratedCb = onSessionMigrated
                Portal.invalidateSession()
                let nextPortal = Portal(saved: migrated) { updated in
                    migratedCb(updated, nextOrigin)
                }
                currentOrigin = nextOrigin
                currentSaved = migrated
                currentPortal = nextPortal
                lock.unlock()
            }
        }
    }

    private static func makeMigratedSaved(from base: Dict, newOrigin: String) -> Dict {
        [
            "origin": newOrigin,
            "token": base["token"] as? String ?? "",
            "adsid": base["adsid"] as? String ?? "",
            "record": Dict(),
        ]
    }
}
#endif
