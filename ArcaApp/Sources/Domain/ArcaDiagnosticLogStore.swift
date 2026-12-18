import Foundation

enum ArcaDiagnosticCategory: String, Codable, CaseIterable, Sendable {
    case device
    case account
    case portal
    case signing
    case renewal
    case system

    var localizedTitle: String {
        switch self {
        case .device: return L("Device")
        case .account: return L("Account")
        case .portal: return L("Developer Portal")
        case .signing: return L("Signing")
        case .renewal: return L("Renewal")
        case .system: return L("System")
        }
    }
}

enum ArcaDiagnosticLevel: String, Codable, Sendable {
    case info
    case success
    case warning
    case error

    var shortTag: String {
        switch self {
        case .info: return "INFO"
        case .success: return "OK"
        case .warning: return "WARN"
        case .error: return "ERR"
        }
    }
}

struct ArcaDiagnosticLogEntry: Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let category: ArcaDiagnosticCategory
    let level: ArcaDiagnosticLevel
    let message: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        category: ArcaDiagnosticCategory,
        level: ArcaDiagnosticLevel,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.level = level
        self.message = message
    }
}

/// Redacts sensitive device, account, filesystem, and token strings before persisting or displaying logs.
enum ArcaDiagnosticRedactor {
    private static let patterns: [(NSRegularExpression, String)] = {
        let specs: [(String, String)] = [
            // PEM / private key headers
            ("-----BEGIN [A-Z0-9 ]+-----[\\s\\S]*?-----END [A-Z0-9 ]+-----", "<pem-redacted>"),
            // Email addresses
            ("[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}", "<email>"),
            // Apple UDID (8-16 hex with dash or 40 hex)
            ("\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\\b", "<udid>"),
            ("\\b[0-9A-Fa-f]{40}\\b", "<udid>"),
            // UUIDs (profile UUIDs, container UUIDs, session IDs)
            ("\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\b", "<uuid>"),
            // Sandbox / filesystem paths
            ("/(?:private/)?(?:var|Users)/[^\\s,;:\"')\\]]+", "<path>"),
            // IPv4:port endpoints
            ("\\b(?:\\d{1,3}\\.){3}\\d{1,3}(?::\\d{2,5})?\\b", "<ip>"),
            // Long opaque tokens / base64 blobs (>= 48 chars)
            ("\\b[A-Za-z0-9+/=_-]{48,}\\b", "<token>")
        ]
        return specs.compactMap { pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
            return (regex, replacement)
        }
    }()

    static func redact(_ raw: String) -> String {
        var text = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        for (regex, replacement) in patterns {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
        }
        return text
    }
}

/// On-device ring buffer of real, redacted runtime diagnostics (max 200 entries).
/// Never stores passwords, 2FA codes, session tokens, private keys, or pairing material.
@MainActor
final class ArcaDiagnosticLogStore {
    static let shared = ArcaDiagnosticLogStore()

    private static let maxEntries = 200
    private(set) var entries: [ArcaDiagnosticLogEntry] = []
    private var observers: [UUID: () -> Void] = [:]
    private var persistWorkItem: DispatchWorkItem?

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("Arca", isDirectory: true)
            .appendingPathComponent("diagnostic_logs.json")
    }

    private init() {
        loadFromDisk()
    }

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    func record(
        category: ArcaDiagnosticCategory,
        level: ArcaDiagnosticLevel = .info,
        message: String
    ) {
        let cleaned = ArcaDiagnosticRedactor.redact(message)
        guard !cleaned.isEmpty else { return }
        let clipped = String(cleaned.prefix(280))
        let entry = ArcaDiagnosticLogEntry(category: category, level: level, message: clipped)
        entries.insert(entry, at: 0)
        if entries.count > Self.maxEntries {
            entries.removeLast(entries.count - Self.maxEntries)
        }
        schedulePersist()
        notifyObservers()
    }

    func clear() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        entries.removeAll()
        try? FileManager.default.removeItem(at: Self.fileURL)
        notifyObservers()
    }

    func exportPlainText(statusSummary: [(String, String)]) -> String {
        let df = ISO8601DateFormatter()
        df.formatOptions = [.withInternetDateTime]
        var lines: [String] = []
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        lines.append("Arca Diagnostics Report")
        lines.append("App: \(ver) (\(build)) · \(Bundle.main.bundleIdentifier ?? "com.arca.app")")
        lines.append("Generated: \(df.string(from: Date()))")
        lines.append("")
        lines.append("[Service Status]")
        for (k, v) in statusSummary {
            lines.append("- \(k): \(v)")
        }
        lines.append("")
        lines.append("[Runtime Logs (\(entries.count))]")
        if entries.isEmpty {
            lines.append("(No logs recorded yet)")
        } else {
            for e in entries {
                lines.append("\(df.string(from: e.timestamp)) [\(e.level.shortTag)] [\(e.category.rawValue)] \(e.message)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func notifyObservers() {
        for cb in observers.values { cb() }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: Self.fileURL),
              let decoded = try? JSONDecoder().decode([ArcaDiagnosticLogEntry].self, from: data) else {
            return
        }
        entries = Array(decoded.prefix(Self.maxEntries))
    }

    private func schedulePersist() {
        persistWorkItem?.cancel()
        let snapshot = entries
        let url = Self.fileURL
        let item = DispatchWorkItem {
            let fm = FileManager.default
            let dir = url.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
            }
        }
        persistWorkItem = item
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4, execute: item)
    }
}
