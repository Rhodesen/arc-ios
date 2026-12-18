import Foundation
let leaf = Data([1])
let expiry = Date(timeIntervalSince1970: 2000000000)
func profile(_ id: String, _ hash: Data = leaf) -> ArcaDeviceProfileSummary {
    .init(uuid: id, bundleID: id, teamID: "T", expirationDate: expiry, certFingerprints: [hash])
}
let target = RenewalProof(root: "a", team: "T", version: "1", leaf: leaf, profiles: [profile("a"), profile("b")])
let app = ArcaDeviceListedApp(bundleID: "a", name: "", version: "1", signer: "", teamID: "T", iconPath: nil)
func check(_ entries: [ArcaDeviceProfileSummary], _ apps: [ArcaDeviceListedApp] = [app]) -> Bool {
    target.matches(.init(apps: apps, expiryByBundleID: [:], profilesByBundleID: Dictionary(grouping: entries, by: { $0.bundleID })))
}
assert(target.valid(for: ["a","b"]))
assert(!target.valid(for: ["a"]))
assert(check(target.profiles))
assert(!check(target.profiles, []))
assert(!check([profile("a")]))
assert(!check([profile("a"), profile("b",Data([2]))]))
assert(!check([profile("c"), profile("b")]))
print("Renewal proof tests passed")
assert(!target.extends(target))
var prior = target
prior.profiles = target.profiles.map {
    .init(uuid: $0.uuid, bundleID: $0.bundleID, teamID: "T", expirationDate: expiry.addingTimeInterval(-120), certFingerprints: [leaf])
}
assert(target.extends(prior))
prior.profiles[1] = target.profiles[1]
assert(!target.extends(prior))
assert(!check(target.profiles, [.init(bundleID: "a", name: "", version: "2", signer: "", teamID: "T", iconPath: nil)]))
assert(!check(target.profiles, [.init(bundleID: "a", name: "", version: "1", signer: "", teamID: "X", iconPath: nil)]))
var bad = target
bad.profiles = [profile("a"), profile("a")]
assert(!bad.valid(for: ["a","b"]))
bad.profiles = [profile("a"), profile("b", Data([3]))]
assert(!bad.valid(for: ["a","b"]))
print("Extension and identity tests passed")
var inferred = app
inferred.inferredTeam = true
assert(!check(target.profiles, [inferred]))
