#if ARCA_REAL_ENGINE
import Foundation

struct RenewalProof: Codable {
    let root: String
    let team: String
    let version: String
    let leaf: Data
    var profiles: [ArcaDeviceProfileSummary]

    var expiry: Date? { profiles.map(\.expirationDate).min() }

    func valid(for components: Set<String>) -> Bool {
        !root.isEmpty && !team.isEmpty && !version.isEmpty && !leaf.isEmpty &&
        components.contains(root) && profiles.count == components.count &&
        Set(profiles.map(\.bundleID)) == components &&
        Set(profiles.map(\.uuid)).count == profiles.count &&
        profiles.allSatisfy {
            !$0.uuid.isEmpty && $0.teamID == team && $0.expirationDate > Date()
                && $0.certFingerprints.contains(leaf)
        }
    }

    func extends(_ old: Self) -> Bool {
        valid(for: Set(old.profiles.map(\.bundleID))) && root == old.root && team == old.team &&
        version == old.version && profiles.allSatisfy { next in
            old.profiles.contains { $0.bundleID == next.bundleID && $0.expirationDate < next.expirationDate }
        }
    }

    func matches(_ device: ArcaDeviceListResult) -> Bool {
        device.apps.contains { !$0.inferredTeam && $0.bundleID == root && $0.teamID == team && $0.version == version }
        && profiles.allSatisfy { wanted in
            device.profilesByBundleID[wanted.bundleID]?.contains {
                $0.uuid == wanted.uuid && $0.bundleID == wanted.bundleID && $0.teamID == team &&
                $0.expirationDate == wanted.expirationDate && $0.certFingerprints.contains(leaf)
            } == true
        }
    }
}
#endif
