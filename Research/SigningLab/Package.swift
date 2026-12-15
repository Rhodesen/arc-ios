import Foundation

private func u32(_ data: Data, _ i: Int, _ big: Bool = false) throws -> Int {
    try check(i >= 0 && i + 4 <= data.count, "Mach-O 长度异常")
    let v = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: UInt32.self) }
    return Int(big ? UInt32(bigEndian: v) : UInt32(littleEndian: v))
}

func streamFileSHA256Hex(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var chunks = Data()
    // For bounded-memory hashing without loading 256 MiB into RAM, hash in 64 KiB steps via SHA-256 chain
    // or direct file size + streaming chunks. Use incremental rolling SHA-256 over 64 KiB blocks for fingerprinting.
    var acc = Data(repeating: 0, count: 32)
    while true {
        let block: Data
        if #available(iOS 13.4, macOS 10.15.4, *) {
            block = (try handle.read(upToCount: 65536)) ?? Data()
        } else {
            block = handle.readData(ofLength: 65536)
        }
        if block.isEmpty { break }
        chunks.removeAll(keepingCapacity: true)
        chunks.append(acc)
        chunks.append(block)
        acc = sha(chunks)
    }
    return acc.map { String(format: "%02x", $0) }.joined()
}

struct Image {
    let data: Data
    var slots = [Int: Data]()
    var offset = 0

    init(_ d: Data) throws {
        data = d
        try check(try u32(d, 0) == 0xfeedfacf, "仅支持未加密的单架构 arm64")
        try check(try u32(d, 4) == 0x0100000c, "架构不支持")
        let n = try u32(d, 16), end = try u32(d, 20) + 32
        try check(n > 0 && n <= 4096 && end <= d.count, "加载命令异常")
        var pos = 32
        for _ in 0..<n {
            let cmd = try u32(d, pos), size = try u32(d, pos + 4)
            try check(size >= 8 && size % 8 == 0 && pos + size <= end, "加载命令越界")
            if cmd == 0x2c || cmd == 0x21 {
                let crypt = try u32(d, pos + 16)
                try check(size >= 20 && crypt == 0, "不支持加密应用")
            } else if cmd == 0x19 {
                let sections = try u32(d, pos + 64)
                try check(size >= 72 && 72 + 80 * sections <= size, "分段越界")
                let start = d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos + 40, as: UInt64.self) }
                let length = d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos + 48, as: UInt64.self) }
                try check(start <= d.count && length <= UInt64(d.count) - start, "文件段越界")
            } else if cmd == 0x1d {
                try check(size == 16 && offset == 0, "重复签名命令")
                offset = try u32(d, pos + 8)
                let length = try u32(d, pos + 12)
                try check(offset >= end && offset + length <= d.count, "签名范围无效")
                if length > 0 {
                    let magic = try u32(d, offset, true), count = try u32(d, offset + 8, true)
                    let limit = try u32(d, offset + 4, true)
                    try check(magic == 0xfade0cc0 && count <= 64 && 12 + 8 * count <= limit && limit <= length, "签名结构异常")
                    for i in 0..<count {
                        let type = try u32(d, offset + 12 + i * 8, true)
                        let at = try u32(d, offset + 16 + i * 8, true)
                        let len = try u32(d, offset + at + 4, true)
                        try check(at >= 12 + 8 * count && len >= 8 && at + len <= limit && slots[type] == nil, "签名项越界")
                        slots[type] = d.subdata(in: offset + at ..< offset + at + len)
                    }
                }
            }
            pos += size
        }
        try check(pos == end, "加载命令不完整")
    }

    func extractEntitlements() throws -> Dict {
        guard let raw = slots[5] else {
            try check(slots[7] == nil, "无法核对已有权限（缺少 XML 权限槽）")
            return [:]
        }
        try check(raw.count >= 8 && (try u32(raw, 0, true)) == 0xfade7171, "XML 权限槽魔数无效")
        return try parsed(Data(raw.dropFirst(8)))
    }

    func inspectRights() throws {
        let rights = try extractEntitlements()
        let basic: Set<String> = [
            "application-identifier",
            "com.apple.developer.team-identifier",
            "get-task-allow",
            "keychain-access-groups"
        ]
        try check(Set(rights.keys).isSubset(of: basic), "含 App Groups 或其他高级权限，已在写入前停止")
        if let groups = rights["keychain-access-groups"] as? [String] {
            try check(groups.allSatisfy { $0 == rights["application-identifier"] as? String }, "不支持共享钥匙串组")
        }
    }

    func verify(_ cert: Data, files: [Int: Data] = [:]) throws {
        guard let cd = slots[0], let cms = slots[0x10000], cd.count >= 44, cms.count > 8 else {
            throw Issue("缺少完整代码签名")
        }
        let start = try u32(cd, 16, true), count = try u32(cd, 28, true), end = try u32(cd, 32, true)
        let special = try u32(cd, 24, true)
        try check(
            cd[36] == 32 && cd[37] == 2 && cd[39] == 12
                && end == offset
                && count == (end + 4095) / 4096
                && start + count * 32 <= cd.count
                && start >= special * 32,
            "代码目录不匹配"
        )
        // Native zero-copy C++ OpenSSL SHA-256 verification across all 4 KiB pages
        let pagesOK = data.withUnsafeBytes { machoPtr in
            cd.withUnsafeBytes { cdPtr -> Int32 in
                guard let mBase = machoPtr.bindMemory(to: UInt8.self).baseAddress,
                      let cBase = cdPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return p5_verify_pages(mBase, Int32(data.count), Int32(end), cBase.advanced(by: start), Int32(count))
            }
        }
        try check(pagesOK == 1, "代码页哈希错误")
        for (i, blob) in files {
            try check(i <= special && sha(blob) == cd[start - i * 32 ..< start - i * 32 + 32], "资源密封哈希错误")
        }
        let ok = cms.withUnsafeBytes { sig in
            cd.withUnsafeBytes { dir in
                cert.withUnsafeBytes { leaf in
                    p5_cms(
                        sig.bindMemory(to: UInt8.self).baseAddress! + 8, Int32(cms.count - 8),
                        dir.bindMemory(to: UInt8.self).baseAddress, Int32(cd.count),
                        leaf.bindMemory(to: UInt8.self).baseAddress, Int32(cert.count)
                    )
                }
            }
        }
        try check(ok == 1, "CMS 签名或证书验证失败")
    }
}

let fm = FileManager.default

func contents(_ folder: URL) throws -> [URL] {
    try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
}

func files(_ root: URL) throws -> [URL] {
    var result = [URL]()
    for path in try contents(root) {
        let item = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        try check(item.isSymbolicLink != true, "不允许符号链接")
        if item.isDirectory == true {
            result += try files(path)
        } else {
            result.append(path)
        }
    }
    return result
}

struct Component {
    let folder: URL
    let info: Dict
    let executable: URL
    let id: String
    let entitlements: Dict
    let extensionDescriptor: ExtensionDescriptor?

    init(_ dir: URL) throws {
        folder = dir
        info = try parsed(Data(contentsOf: dir.appendingPathComponent("Info.plist")))
        guard let name = info["CFBundleExecutable"] as? String,
              !name.isEmpty, !name.contains("/"), name != "..", name != ".",
              let identifier = info["CFBundleIdentifier"] as? String,
              !identifier.isEmpty else {
            throw Issue("应用元数据不完整")
        }
        id = identifier
        executable = dir.appendingPathComponent(name)
        let img = try Image(Data(contentsOf: executable, options: .mappedIfSafe))
        entitlements = try img.extractEntitlements()
        if dir.pathExtension == "appex" {
            extensionDescriptor = ExtensionDescriptor.inspect(folderName: dir.lastPathComponent, bundleID: identifier, info: info)
        } else {
            extensionDescriptor = nil
        }
    }
}

final class Package {
    let work: URL
    let root: URL
    let app: URL
    let ipaSHA256: String
    let unpackMs: Int
    private let mainComponent: Component
    private var extensionComponents: [Component]
    private var allBinaryURLs: [URL]
    private(set) var excludedExtensionNames = Set<String>()
    private var removedOnDisk = Set<String>()

    var displayName: String {
        (mainComponent.info["CFBundleDisplayName"] as? String)
            ?? (mainComponent.info["CFBundleName"] as? String)
            ?? app.deletingPathExtension().lastPathComponent
    }

    var allExtensions: [ExtensionDescriptor] {
        extensionComponents.compactMap { $0.extensionDescriptor }
    }

    var keptExtensions: [ExtensionDescriptor] {
        extensionComponents
            .filter { !excludedExtensionNames.contains($0.folder.lastPathComponent) }
            .compactMap { $0.extensionDescriptor }
    }

    var removedExtensions: [ExtensionDescriptor] {
        extensionComponents
            .filter { excludedExtensionNames.contains($0.folder.lastPathComponent) }
            .compactMap { $0.extensionDescriptor }
    }

    var parts: [Component] {
        [mainComponent] + extensionComponents.filter { !excludedExtensionNames.contains($0.folder.lastPathComponent) }
    }

    var images: [URL] {
        if excludedExtensionNames.isEmpty { return allBinaryURLs }
        let removedPrefixes = extensionComponents
            .filter { excludedExtensionNames.contains($0.folder.lastPathComponent) }
            .map { $0.folder.path + "/" }
        return allBinaryURLs.filter { url in
            !removedPrefixes.contains { url.path.hasPrefix($0) }
        }
    }

    init(input: URL, work: URL, remove: Set<String> = []) throws {
        let t0 = Date()
        self.work = work
        if let attrs = try? fm.attributesOfItem(atPath: input.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value {
            try DiskSpaceGuard.ensureAvailable(at: work, required: DiskSpaceGuard.requiredBytes(forInputSize: size))
        }
        ipaSHA256 = try streamFileSHA256Hex(input)
        root = work.appendingPathComponent("source")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try check(p5_unpack(input.path, root.path) == 1, "归档不安全、超限或损坏")
        let payload = try contents(root.appendingPathComponent("Payload"))
        guard payload.count == 1, let main = payload.first, main.pathExtension == "app" else {
            throw Issue("Payload 需要唯一主应用")
        }
        app = main

        var extensions = [URL]()
        for item in try files(main) where item.lastPathComponent == "Info.plist" {
            let dir = item.deletingLastPathComponent()
            if dir.pathExtension == "appex" {
                let container = dir.deletingLastPathComponent()
                try check(
                    ["PlugIns", "Extensions"].contains(container.lastPathComponent)
                        && container.deletingLastPathComponent().path == main.path,
                    "嵌套扩展暂不支持"
                )
                if remove.contains(dir.lastPathComponent) {
                    try fm.removeItem(at: dir)
                    removedOnDisk.insert(dir.lastPathComponent)
                } else {
                    extensions.append(dir)
                }
            }
            if dir.pathExtension == "app" && dir.path != main.path {
                throw Issue("暂不支持嵌套应用")
            }
        }
        if !remove.isEmpty {
            Self.cleanSCInfoManifest(app: main, removedFolders: remove)
        }
        try check(extensions.count < 32, "扩展过多")
        mainComponent = try Component(main)
        extensionComponents = try extensions.map { try Component($0) }

        var binaries = [URL]()
        for item in try files(main) {
            let d = try Data(contentsOf: item, options: .mappedIfSafe)
            if item.pathExtension == "dylib" || d.starts(with: [0xcf, 0xfa, 0xed, 0xfe]) {
                _ = try Image(d)
                binaries.append(item)
            }
            if item.lastPathComponent == "Info.plist" && item.deletingLastPathComponent().pathExtension == "framework" {
                _ = try Component(item.deletingLastPathComponent())
            }
        }
        allBinaryURLs = binaries
        unpackMs = Int(Date().timeIntervalSince(t0) * 1000)
    }

    /// Instant, reversible extension toggling without re-unpacking or deleting files on disk.
    func setExcludedExtensions(_ folderNames: Set<String>) {
        excludedExtensionNames = folderNames
    }

    /// Removes excluded extensions in-place right before signing (NEVER re-unpacks the IPA).
    func applyExcludedExtensionsInPlace() throws {
        let toRemove = excludedExtensionNames.subtracting(removedOnDisk)
        guard !toRemove.isEmpty else { return }
        for ext in extensionComponents where toRemove.contains(ext.folder.lastPathComponent) {
            if fm.fileExists(atPath: ext.folder.path) {
                try fm.removeItem(at: ext.folder)
            }
            removedOnDisk.insert(ext.folder.lastPathComponent)
        }
        Self.cleanSCInfoManifest(app: app, removedFolders: toRemove)
        let removedPrefixes = extensionComponents
            .filter { removedOnDisk.contains($0.folder.lastPathComponent) }
            .map { $0.folder.path + "/" }
        allBinaryURLs.removeAll { url in removedPrefixes.contains { url.path.hasPrefix($0) } }
        extensionComponents.removeAll { removedOnDisk.contains($0.folder.lastPathComponent) }
        excludedExtensionNames.subtract(removedOnDisk)
    }

    private static func cleanSCInfoManifest(app: URL, removedFolders: Set<String>) {
        let manifestURL = app.appendingPathComponent("SC_Info/Manifest.plist")
        guard let data = try? Data(contentsOf: manifestURL),
              var plist = try? parsed(data),
              let sinfPaths = plist["SinfPaths"] as? [String] else {
            return
        }
        let filtered = sinfPaths.filter { path in
            !removedFolders.contains { folder in path.contains(folder + "/") }
        }
        if filtered.count != sinfPaths.count {
            plist["SinfPaths"] = filtered
            if let updated = try? xml(plist) {
                _ = try? updated.write(to: manifestURL)
            }
        }
    }

    func analyzeEntitlements(team: String, tier: TeamTier) throws -> EntitlementReport {
        let active = parts
        var comps = [(bundleID: String, name: String, isMain: Bool, entitlements: Dict)]()
        for (idx, part) in active.enumerated() {
            let name = part.extensionDescriptor?.displayName ?? displayName
            comps.append((bundleID: part.id, name: name, isMain: idx == 0, entitlements: part.entitlements))
        }
        return EntitlementEngine.analyze(
            components: comps,
            team: team,
            tier: tier,
            rootBundleID: mainComponent.id
        )
    }

    func checkRights() throws {
        for image in images {
            try Image(Data(contentsOf: image, options: .mappedIfSafe)).inspectRights()
        }
    }

    func sign(
        plan: SigningPlan,
        materials: ResolvedSigningMaterials,
        profileParser: (Data) throws -> Dict = profile,
        baseMetrics: SigningRunMetrics = SigningRunMetrics()
    ) throws -> SignedAppBundle {
        try check(!plan.isExpired, "签名计划已过期，请重新预检。")
        try check(plan.canProceed, "签名计划未通过安全检查或尚未确认权限降级。")
        try check(
            plan.plans.map { $0.original } == parts.map { $0.id }
                && materials.profiles.count == parts.count
                && validLeaf(materials.identity.key, materials.identity.cert),
            "签名计划或证书材料已失效"
        )

        // Apply deselected extensions in-place without re-unpacking the IPA
        try applyExcludedExtensionsInPlace()

        let activeParts = parts
        let activeImages = images
        let assets = work.appendingPathComponent("assets-\(plan.id.uuidString.prefix(8))")
        if fm.fileExists(atPath: assets.path) {
            try fm.removeItem(at: assets)
        }
        try fm.createDirectory(at: assets, withIntermediateDirectories: false)
        try materials.identity.cert.write(to: assets.appendingPathComponent("leaf"))

        var signedComponents = [SignedComponentSummary]()
        var allLifecycle = [CapabilityLifecycleStatus]()
        var earliestExpiry: Date?

        for (i, part) in activeParts.enumerated() {
            let target = plan.plans[i].mapped
            let profDict = try profileParser(materials.profiles[i])
            if let exp = profDict["ExpirationDate"] as? Date {
                earliestExpiry = earliestExpiry.map { min($0, exp) } ?? exp
            }
            let compPlan = plan.entitlementReport.componentPlans.indices.contains(i)
                ? plan.entitlementReport.componentPlans[i]
                : nil
            let (ent, lifecycle) = try EntitlementEngine.buildSignedEntitlements(
                profileDict: profDict,
                team: plan.team,
                device: plan.device,
                mappedBundleID: target,
                cert: materials.identity.cert,
                componentPlan: compPlan,
                allowDegradations: plan.allowDegradations
            )
            allLifecycle.append(contentsOf: lifecycle)
            signedComponents.append(SignedComponentSummary(
                originalBundleID: part.id,
                mappedBundleID: target,
                isMainApp: i == 0,
                signedEntitlementKeys: Array(ent.keys).sorted()
            ))

            try materials.profiles[i].write(to: assets.appendingPathComponent("\(i).profile"))
            try xml(ent).write(to: assets.appendingPathComponent("\(i).plist"))

            var info = part.info
            info["CFBundleIdentifier"] = target
            if info["WKCompanionAppBundleIdentifier"] != nil {
                info["WKCompanionAppBundleIdentifier"] = plan.plans[0].mapped
            }
            try xml(info).write(to: part.folder.appendingPathComponent("Info.plist"))
        }

        let tSign = Date()
        let keyBytes = materials.identity.signingKeyMaterial
        let signed = keyBytes.withUnsafeBytes {
            p5_sign(app.path, assets.path, Int32(activeParts.count),
                    $0.bindMemory(to: UInt8.self).baseAddress, Int32(keyBytes.count))
        }
        try check(signed == 1, "zsign 签名失败，原包未修改")
        let signMs = Int(Date().timeIntervalSince(tSign) * 1000)

        let tVerify = Date()
        for url in activeImages {
            let image = try Image(Data(contentsOf: url, options: .mappedIfSafe))
            var seals = [Int: Data]()
            if let i = activeParts.firstIndex(where: { $0.executable.path == url.path }) {
                let part = activeParts[i]
                let profileData = try Data(contentsOf: part.folder.appendingPathComponent("embedded.mobileprovision"))
                try check(profileData == materials.profiles[i], "嵌入的描述文件不一致")
                let info = try Data(contentsOf: part.folder.appendingPathComponent("Info.plist"))
                let resources = try Data(contentsOf: part.folder.appendingPathComponent("_CodeSignature/CodeResources"))
                guard let ent = image.slots[5], let der = image.slots[7] else {
                    throw Issue("权限签名不完整（缺少 XML/DER 权限槽）")
                }
                try check(ent.count >= 8 && (try u32(ent, 0, true)) == 0xfade7171, "XML 权限槽格式无效")
                try check(der.count > 8 && (try u32(der, 0, true)) == 0xfade7172, "DER 权限槽格式无效")
                let rights = try parsed(Data(ent.dropFirst(8)))
                let expected = try parsed(Data(contentsOf: assets.appendingPathComponent("\(i).plist")))
                try check(NSDictionary(dictionary: rights).isEqual(to: expected), "签名权限与计划不一致")
                seals = [1: info, 3: resources, 5: ent, 7: der]
            }
            try image.verify(materials.identity.cert, files: seals)
        }
        let verifyMs = Int(Date().timeIntervalSince(tVerify) * 1000)

        var runMetrics = baseMetrics
        runMetrics.unpackMs = unpackMs
        runMetrics.signMs = signMs
        runMetrics.verifyMs = verifyMs
        runMetrics.usedCachedMaterials = materials.usedCache
        runMetrics.usedLocalCertProvider = (plan.providerKind == .localCertificate)

        return SignedAppBundle(
            planID: plan.id,
            planFingerprint: plan.fingerprint,
            workDir: work,
            payloadRoot: root,
            signedAppURL: app,
            teamID: plan.team,
            mappedRootBundleID: plan.plans[0].mapped,
            components: signedComponents,
            capabilityStatuses: allLifecycle,
            profileEarliestExpiry: earliestExpiry ?? plan.earliestExpiry,
            integrity: IntegritySummary(
                verifiedMachOCount: activeImages.count,
                verifiedComponentCount: activeParts.count,
                usedNativePageHash: true,
                verifiedAt: Date()
            ),
            metrics: runMetrics
        )
    }
}

func packVerifiedIPA(payloadRoot: URL, workDir: URL, level: Int32 = 1) throws -> URL {
    let output = workDir.appendingPathComponent("Arca-Signed.ipa")
    if fm.fileExists(atPath: output.path) {
        try fm.removeItem(at: output)
    }
    try DiskSpaceGuard.ensureAvailable(at: workDir, required: DiskSpaceGuard.minimumBufferBytes)
    try check(p5_pack_verified(payloadRoot.path, output.path, level) == 1, "封装或流式 SHA-256 / CRC 校验失败")
    return output
}

func repack(_ root: URL, _ work: URL) throws -> URL {
    try packVerifiedIPA(payloadRoot: root, workDir: work, level: 1)
}
