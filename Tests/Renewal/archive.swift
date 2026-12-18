let id = "test." + UUID().uuidString
let src = FileManager.default.temporaryDirectory.appendingPathComponent(id)
defer {
    try? FileManager.default.removeItem(at: src)
    ArcaManagedAppStore.removeArchive(forBundleID: id)
}
func archive(_ hash: String) throws {
    try ArcaManagedAppStore.saveArchive(fromIPA: src, mappedBundleID: id, originalBundleID: id,
        displayName: "", excludedExtensionFolders: [], allowDegradations: false, expectedDigest: hash)
}
try Data("abc".utf8).write(to: src)
try archive("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
let first = ArcaManagedAppStore.loadArchive(forBundleID: id)!
try Data(repeating: 120, count: 1048580).write(to: src)
do { try archive("wrong"); fatalError("published corrupted archive") } catch {}
assert(ArcaManagedAppStore.loadArchive(forBundleID: id)?.manifest == first.manifest)
assert((try? Data(contentsOf: first.ipaURL)) == Data("abc".utf8))
try archive(ArcaManagedAppStore.digest(src))
let next = ArcaManagedAppStore.loadArchive(forBundleID: id)!
assert(next.ipaURL != first.ipaURL)
assert(!FileManager.default.fileExists(atPath: first.ipaURL.path))
let legacy = ArcaManagedAppArchive(mappedBundleID: id, originalBundleID: id, displayName: "",
    excludedExtensionFolders: [], allowDegradations: false, archivedAt: Date())
let dir = next.ipaURL.deletingLastPathComponent()
try FileManager.default.moveItem(at: next.ipaURL, to: dir.appendingPathComponent("source.ipa"))
try JSONEncoder().encode(legacy).write(to: dir.appendingPathComponent("manifest.json"))
assert(ArcaManagedAppStore.loadArchive(forBundleID: id)?.ipaURL.lastPathComponent == "source.ipa")
print("Archive publication and compatibility tests passed")
assert(!ArcaManagedAppStore.removeArchive(forBundleID: id, expected: first.manifest))
assert(ArcaManagedAppStore.hasArchive(forBundleID: id))
