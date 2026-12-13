import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Only pass addresses explicitly approved for this device and network.
public struct Endpoint: Sendable, Hashable {
    public let host: String
    public let port: UInt16
    public init?(_ host: String, _ port: String) {
        var value = in_addr()
        guard host.utf8.count <= 15, !host.utf8.contains(0),
              inet_pton(AF_INET, host, &value) == 1,
              (1...223).contains(value.s_addr.bigEndian >> 24),
              port.utf8.count <= 5, port.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = UInt16(port), number > 0 else { return nil }
        self.host = host
        self.port = number
    }
}

public enum Outcome: String, Error, CaseIterable, Sendable {
    case noEndpoint, configuration, unreachable, connectTimeout, refused, permission, unsupported
    case closedBeforeRequest, emptyReply
    case invalid, oversized, interrupted, responseTimeout, pairing, matched
    case loopbackStopped, peerUnavailable, portBusy, changed, cancelled, inactive, busy
    public var level: Int? {
        switch self {
        case .matched: return 3
        case .closedBeforeRequest, .emptyReply, .invalid, .oversized, .interrupted, .responseTimeout, .pairing: return 2
        case .unreachable, .refused, .connectTimeout: return 0
        default: return nil
        }
    }
    public var diagnostic: String { (level.map { "L\($0)" } ?? "unknown") + " " + rawValue }
    public func report(milliseconds: Int) -> String { "\(diagnostic) · \(milliseconds) ms" }
}

struct PathChanges<Path: Equatable> {
    private var previous: Path?
    mutating func update(_ path: Path) -> Bool {
        defer { previous = path }
        return previous != nil && previous != path
    }
}

public actor TransportManager {
    public typealias Check = @Sendable (Endpoint) async -> Outcome
    private let check: Check?
    private let ttl: TimeInterval
    private var cache: (Endpoint, TimeInterval)?
    private var active = true
    private final class Flight {
        let endpoints: [Endpoint]
        let task: Task<[Outcome], Never>
        var stop: Outcome?
        init(_ endpoints: [Endpoint], _ check: @escaping Check) {
            self.endpoints = endpoints
            task = Task.detached {
                var results = [Outcome]()
                for endpoint in endpoints {
                    if Task.isCancelled { return [.cancelled] }
                    let result = await check(endpoint)
                    results.append(result)
                    if [.matched, .permission, .pairing, .cancelled, .changed, .unsupported].contains(result) { break }
                }
                return results
            }
        }
    }
    private var flight: Flight?

    public init(ttl: TimeInterval = 60, check: Check? = nil) {
        self.ttl = ttl
        self.check = check
    }

    public func invalidate(_ reason: Outcome = .changed) {
        cache = nil
        flight?.stop = reason == .cancelled ? .cancelled : .changed
        flight?.task.cancel()
        flight = nil
    }

    public func setActive(_ value: Bool) {
        if active != value { invalidate() }
        active = value
    }

    /// Ordered evidence-backed hints. Never use a cached address after consent is withdrawn.
    public func run(_ hints: [Endpoint], existing: Endpoint? = nil, manual: Endpoint? = nil) async -> [Outcome] {
        await run(hints, existing: existing, manual: manual, trace: ProbeTrace())
    }

    func run(_ hints: [Endpoint], existing: Endpoint?, manual: Endpoint?, trace: ProbeTrace) async -> [Outcome] {
        guard active else { return [.inactive] }
        guard !Task.isCancelled else { return [.cancelled] }
        var order = [Endpoint]()
        func append(_ endpoint: Endpoint?) {
            if let endpoint, !order.contains(endpoint) { order.append(endpoint) }
        }
        append(existing)
        let allowed = hints.prefix(4)
        if let (e, expiry) = cache, expiry > ProcessInfo.processInfo.systemUptime,
           allowed.contains(e) || e == manual { append(e) }
        for e in allowed where order.count < (manual == nil ? 4 : 3) { append(e) }
        append(manual)
        guard !order.isEmpty else { return [.noEndpoint] }
        let current: Flight
        if let pending = flight {
            guard pending.endpoints == order else { return [.busy] }
            current = pending
        } else {
            current = Flight(order, check ?? { Probe.check($0, trace: trace) })
            flight = current
        }
        let values = await current.task.value
        if let reason = current.stop { return [reason] }
        if current === flight {
            flight = nil
            cache = nil
            if let index = values.firstIndex(of: .matched) {
                cache = (order[index], ProcessInfo.processInfo.systemUptime + ttl)
            }
        }
        return values
    }
}
