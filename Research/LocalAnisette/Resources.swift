import Foundation
import CryptoKit
import ZIPFoundation
#if canImport(AnisetteKit)
import AnisetteKit
#endif

// Only handles public static assets. No account state, provisioning, or executable loading.
private final class AppleOnly: NSObject, URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > Resources.size { downloadTask.cancel() }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

enum Resources {
    enum Failure: String, Error { case unauthorized, download, package, contents, cache, provider }
    static let size: Int64 = 142139820
    private static let digest = "9aab4e3bfd44b509dd657b030d46df536c5592512c256fc59012cce47a2e9c9c"
    private static let files = [
        ("libCoreADI.so", 1792592, "9d5b557cf3faf88c34c394ab2cd7fc1a3b4acf3aed51f28cd0bc093858107c22"),
        ("libstoreservicescore.so", 2388480, "bd335e6963ba5ae2f5babca613435ad56d2660a9aee37df35f876c458d105ce4")
    ]
    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func valid(_ root: URL) throws -> Bool {
        for (name, length, sha) in files {
            let url = root.appendingPathComponent(name)
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  info.fileSize == length, try hash(Data(contentsOf: url)) == sha else { return false }
        }
        return true
    }

    private static func fetch(into directory: URL?) async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.urlCredentialStorage = nil
        cfg.timeoutIntervalForResource = 210
        let session = URLSession(configuration: cfg, delegate: AppleOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let source = URL(string: "https://apps.mzstatic.com/content/android-apple-music-apk/applemusic.apk")!
        let (apk, response) = try await session.download(from: source)
        defer { try? FileManager.default.removeItem(at: apk) }
        if (response as? HTTPURLResponse)?.statusCode == 401 { throw Failure.unauthorized }
        guard response.url == source, (response as? HTTPURLResponse)?.statusCode == 200,
              try apk.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(size),
              try hash(Data(contentsOf: apk, options: .alwaysMapped)) == digest else { throw Failure.package }

        let archive = try Archive(url: apk, accessMode: .read)
        for (name, length, sha) in files {
            let matches = archive.filter { $0.path == "lib/arm64-v8a/" + name }
            guard matches.count == 1, let entry = matches.first, entry.type == .file,
                  entry.uncompressedSize == UInt64(length) else { throw Failure.contents }
            var data = Data()
            let crc = try archive.extract(entry) { chunk in
                guard chunk.count <= length - data.count else { throw Failure.contents }
                data.append(chunk)
            }
            guard crc == entry.checksum, data.count == length, hash(data) == sha else { throw Failure.contents }
            if let directory {
                try data.write(to: directory.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
            }
        }
    }

    static func verifyDownload() async throws {
        try await fetch(into: nil)
    }

    #if canImport(AnisetteKit)
    static func check(offline: Bool, testCorruption: Bool) async throws {
        let fm = FileManager.default
        let base = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = base.appendingPathComponent(digest, isDirectory: true)
        if !fm.fileExists(atPath: root.path) {
            guard !offline else { throw Failure.cache }
            let stage = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            defer { if fm.fileExists(atPath: stage.path) { try? fm.removeItem(at: stage) } }
            try await fetch(into: stage)
            guard try valid(stage) else { throw Failure.contents }
            try fm.moveItem(at: stage, to: root)
        }
        guard try valid(root) else { throw Failure.cache }
        do {
            _ = try AnisetteClient(provisioningDir: fm.temporaryDirectory, libraryDirectoryResolver: { root })
        } catch { throw Failure.provider }
        #if targetEnvironment(simulator)
        if testCorruption {
            let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fm.copyItem(at: root, to: scratch)
            defer { try? fm.removeItem(at: scratch) }
            let file = scratch.appendingPathComponent(files[0].0)
            var data = try Data(contentsOf: file)
            data[0] ^= 1
            try data.write(to: file, options: .atomic)
            guard try !valid(scratch) else { throw Failure.cache }
        }
        #endif
    }
    #endif
}
