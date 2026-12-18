import Foundation

/// Secure HTTPS IPA downloader for "Import IPA from URL" (inspired by SideStore's direct URL import).
/// - Strict HTTPS with system TLS verification; follows HTTPS redirects (e.g. GitHub Releases / CDN)
///   and refuses plaintext HTTP downgrade redirects.
/// - Streams directly to disk via `URLSessionDownloadTask` (low RAM even for 1GB+ IPAs).
/// - Validates HTTP 200..299 status, minimum size, and ZIP Local File Header (`PK\x03\x04`)
///   so HTML error pages or broken links fail cleanly with an actionable message.
final class ArcaURLIPADownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {

    enum DownloadError: LocalizedError {
        case insecureRedirect
        case httpStatus(Int)
        case invalidIPAArchive
        case cancelled
        case transport(String)

        var errorDescription: String? {
            switch self {
            case .insecureRedirect:
                return L("Download refused: server redirected to an insecure HTTP URL.")
            case .httpStatus(let code):
                return L("Server returned HTTP %lld.", code)
            case .invalidIPAArchive:
                return L("The downloaded file is not a valid IPA archive. Make sure the link points directly to an .ipa file.")
            case .cancelled:
                return L("Download cancelled.")
            case .transport(let detail):
                return detail
            }
        }
    }

    private let sourceURL: URL
    private let onProgress: @MainActor (Int64, Int64) -> Void
    private let onCompletion: @MainActor (Result<URL, DownloadError>) -> Void

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var finished = false
    private var userCancelled = false
    private var rejectedRedirect = false
    private var lastProgressReportTime: TimeInterval = 0

    init(
        url: URL,
        onProgress: @escaping @MainActor (Int64, Int64) -> Void,
        onCompletion: @escaping @MainActor (Result<URL, DownloadError>) -> Void
    ) {
        self.sourceURL = url
        self.onProgress = onProgress
        self.onCompletion = onCompletion
        super.init()
    }

    func start() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = TimeInterval(GeneralPreferences.downloadTimeout)
        cfg.timeoutIntervalForResource = 900
        cfg.waitsForConnectivity = false
        cfg.httpAdditionalHeaders = [
            "Accept": "application/octet-stream, application/zip, */*",
        ]

        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.qualityOfService = .userInitiated

        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: delegateQueue)
        var req = URLRequest(url: sourceURL)
        req.timeoutInterval = cfg.timeoutIntervalForRequest
        req.httpMethod = "GET"
        let t = s.downloadTask(with: req)

        lock.lock()
        self.session = s
        self.task = t
        lock.unlock()

        t.resume()
    }

    func cancel() {
        lock.lock()
        userCancelled = true
        let t = task
        let s = session
        lock.unlock()
        t?.cancel()
        s?.invalidateAndCancel()
    }

    // MARK: - URLSessionTaskDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if request.url?.scheme?.lowercased() == "https" {
            completionHandler(request)
        } else {
            lock.lock()
            rejectedRedirect = true
            lock.unlock()
            completionHandler(nil)
            task.cancel()
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date.timeIntervalSinceReferenceDate
        let shouldEmit: Bool
        lock.lock()
        if finished || userCancelled {
            shouldEmit = false
        } else if now - lastProgressReportTime >= 0.12 ||
            (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite) {
            lastProgressReportTime = now
            shouldEmit = true
        } else {
            shouldEmit = false
        }
        lock.unlock()

        guard shouldEmit else { return }
        let progressHandler = onProgress
        Task { @MainActor in
            progressHandler(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            completeOnce(.failure(.httpStatus(http.statusCode)))
            return
        }

        let stagingDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("arca-url-ipa-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fileName = resolvedFileName(response: downloadTask.response)
        let destURL = stagingDir.appendingPathComponent(fileName)

        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: destURL)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            completeOnce(.failure(.transport("保存下载文件失败（\(error.localizedDescription)）。")))
            return
        }

        // Validate minimum size and ZIP local file header (`PK\x03\x04`).
        guard isValidZIPArchive(at: destURL) else {
            try? FileManager.default.removeItem(at: stagingDir)
            completeOnce(.failure(.invalidIPAArchive))
            return
        }

        completeOnce(.success(destURL))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        guard let error else { return }

        lock.lock()
        let wasCancelled = userCancelled
        let wasInsecureRedirect = rejectedRedirect
        lock.unlock()

        if wasInsecureRedirect {
            completeOnce(.failure(.insecureRedirect))
        } else if wasCancelled || (error as NSError).code == NSURLErrorCancelled {
            completeOnce(.failure(.cancelled))
        } else {
            completeOnce(.failure(.transport(error.localizedDescription)))
        }
    }

    // MARK: - Helpers

    private func completeOnce(_ result: Result<URL, DownloadError>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let s = session
        session = nil
        task = nil
        lock.unlock()

        s?.finishTasksAndInvalidate()
        let handler = onCompletion
        Task { @MainActor in
            handler(result)
        }
    }

    private func resolvedFileName(response: URLResponse?) -> String {
        let candidates: [String?] = [
            response?.suggestedFilename,
            sourceURL.lastPathComponent,
        ]
        for raw in candidates {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  trimmed != "/",
                  trimmed.lowercased() != "unknown",
                  trimmed.lowercased() != "download" else { continue }
            let safe = trimmed
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
            return safe.lowercased().hasSuffix(".ipa") ? safe : "\(safe).ipa"
        }
        return "Imported.ipa"
    }

    private func isValidZIPArchive(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size >= 1024,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else {
            return false
        }
        let bytes = [UInt8](magic)
        return bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04
    }
}
