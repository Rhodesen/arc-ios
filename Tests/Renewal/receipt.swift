// Synthetic types for the signing/provider boundary only.
struct Component { let componentBundleID: String; let originalRaw: [String: Any] }
struct SigningPlan {
    struct Report { let componentPlans: [Component] }
    struct Entry { let mapped: String }
    let entitlementReport: Report
    let plans: [Entry]
    let team: String
}
struct ResolvedSigningMaterials {
    struct Identity { let cert: Data }
    let identity: Identity
    let profiles: [Data]
}
struct Package { struct Part { let info: [String:Any] }; let parts: [Part] }
enum ArcaP06DeviceBridge {
    static func parseProfileMetadata(_ data: Data) -> ArcaDeviceProfileSummary? { nil }
    static func listInstalledApps(record: Data, ip: UInt32, port: UInt16) throws -> ArcaDeviceListResult { throw Issue("offline") }
}

let proof = RenewalProof(root: id, team: "T", version: "1", leaf: leaf, profiles: [profile(id)])
var receipt = RenewalReceipt(proof: proof, sourceDigest: "hash", fromURL: false, permissions: [:])
defer { RenewalReceipt.forget(id) }
try receipt.begin()
assert(RenewalReceipt.load(id)?.pending == true)
do {
    _ = try receipt.verify(record: Data(), ip: 0, port: 0)
    fatalError("offline readback accepted")
} catch {}
assert(RenewalReceipt.load(id)?.pending == true)
let device = ArcaDeviceListResult(apps: [.init(bundleID: id, name: "", version: "1", signer: "", teamID: "T", iconPath: nil)], expiryByBundleID: [:], profilesByBundleID: [id: proof.profiles])
let stale = receipt
try receipt.begin()
do { try stale.confirm(device); fatalError("old transaction accepted") } catch {}
try receipt.confirm(device)
assert(RenewalReceipt.load(id)?.pending == false)
print("Interrupted write and recovery tests passed")
