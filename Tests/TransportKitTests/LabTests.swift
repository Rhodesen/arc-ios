import XCTest
@testable import TransportKit

private actor Counter {
    var seen: [Endpoint] = []
    func add(_ e: Endpoint) { seen.append(e) }
}

private actor ProbeGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    private var released = false

    func pause() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            waiting = continuation
            started?.resume()
            started = nil
        }
    }

    func waitForProbe() async {
        if waiting == nil { await withCheckedContinuation { started = $0 } }
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

final class LabTests: XCTestCase {
    let a = Endpoint("127.0.0.1", "1")!
    let b = Endpoint("127.0.0.1", "2")!
    let c = Endpoint("127.0.0.1", "3")!

    func testValidation() {
        for host in ["", "localhost", "0.0.0.0", "224.0.0.1", "255.255.255.255", "127.1", "127.0.0.1\0x"] {
            XCTAssertNil(Endpoint(host, "1"))
        }
        for port in ["", "0", "65536", "-1", " 1", "+1"] { XCTAssertNil(Endpoint(a.host, port)) }
        XCTAssertNotNil(Endpoint(a.host, "65535"))
    }

    func testSelection() async {
        let log = Counter()
        let target = b
        let lab = TransportManager { e in
            await log.add(e)
            return e == target ? .matched : .refused
        }
        let empty = await lab.run([])
        XCTAssertEqual(empty, [.noEndpoint])
        let first = await lab.run([a,a,b,c])
        XCTAssertEqual(first, [.refused,.matched])
        let second = await lab.run([a,b,c])
        XCTAssertEqual(second, [.matched])
        _ = await lab.run([a,b,c], existing: c)
        await lab.invalidate()
        _ = await lab.run([a,b])
        let seen = await log.seen
        XCTAssertEqual(seen, [a,b,b,c,b,a,b])
    }

    func testExpiryAndManual() async {
        let lab = TransportManager(ttl: 0) { [b] in $0 == b ? .matched : .unreachable }
        for _ in 0..<2 {
            let r = await lab.run([a], manual: b)
            XCTAssertEqual(r, [.unreachable,.matched])
        }
        let r = await lab.run([a,c,a,c,a,c], manual: b)
        XCTAssertEqual(r.last, .matched)
    }

    func testMergeAndCancel() async {
        let log = Counter()
        let lab = TransportManager { e in
            await log.add(e)
            try? await Task.sleep(nanoseconds: 500_000_000)
            return .matched
        }
        let tasks = (0..<8).map { _ in Task { await lab.run([a]) } }
        try? await Task.sleep(nanoseconds: 60_000_000)
        let other = await lab.run([b])
        XCTAssertEqual(other, [.busy])
        await lab.invalidate(.cancelled)
        for task in tasks {
            let r = await task.value
            XCTAssertEqual(r, [.cancelled])
        }
        let seen = await log.seen
        XCTAssertEqual(seen.count, 1)
    }

    func testLifecycle() async {
        let gate = ProbeGate()
        let lab = TransportManager { _ in
            await gate.pause()
            return .matched
        }
        let pending = Task { await lab.run([a]) }
        await gate.waitForProbe()
        await lab.invalidate()
        await gate.release()
        let r = await pending.value
        XCTAssertEqual(r, [.changed])
        await lab.setActive(false)
        let blocked = await lab.run([a])
        XCTAssertEqual(blocked,[.inactive])
        await lab.setActive(true)
        let fresh = await lab.run([a])
        XCTAssertEqual(fresh,[.matched])
    }

    func testParserAndPrivacy() throws {
        func decode(_ dict: [String:String]) throws -> Outcome {
            Probe.decode(try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0))
        }
        XCTAssertEqual(try decode(["Type":"com.apple.mobile.lockdown"]), .matched)
        XCTAssertEqual(try decode(["Type":"com.apple.mobile.lockdown","Error":"InvalidHostID"]), .pairing)
        XCTAssertEqual(try decode(["Type":"other"]), .invalid)
        XCTAssertEqual(Probe.decode(Data("HTTP/1.1 200 OK".utf8)), .invalid)
        XCTAssertEqual(Probe.decode(Data(repeating: 0, count: 65537)), .oversized)
        for result in Outcome.allCases {
            XCTAssertFalse(result.diagnostic.contains(a.host))
            XCTAssertTrue(result.diagnostic.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " })
            if result != .matched { XCTAssertNotEqual(result.level, 3) }
        }
    }

    func testBoundedAndFailureClasses() async {
        let log = Counter()
        let lab = TransportManager { e in
            await log.add(e)
            return .connectTimeout
        }
        let candidates = (4...10).map { Endpoint(a.host, String($0))! }
        let result = await lab.run(candidates, existing: a, manual: b)
        XCTAssertEqual(result, Array(repeating: .connectTimeout, count: 4))
        let attempts = await log.seen
        XCTAssertEqual(attempts, [a,candidates[0],candidates[1],b])
        XCTAssertEqual(Probe.connectionError(ETIMEDOUT), .connectTimeout)
        XCTAssertEqual(Probe.connectionError(EPERM), .permission)
        XCTAssertEqual(Probe.connectionError(EADDRINUSE), .portBusy)
        let auth = TransportManager { _ in .pairing }
        let refused = await auth.run([a,b])
        XCTAssertEqual(refused,[.pairing])
    }

    func testExportOnlyIncludesFixedFields() {
        let line = Outcome.matched.report(milliseconds: 35)
        XCTAssertEqual(line, "L3 matched · 35 ms")
        XCTAssertEqual(Outcome.invalid.report(milliseconds: 3), "L2 invalid · 3 ms")
        for item in Outcome.allCases {
            let log = item.report(milliseconds: 1)
            XCTAssertFalse(log.contains(a.host))
            XCTAssertFalse(log.contains("com.apple.mobile.lockdown"))
        }
    }

    func testBinaryTypeReply() throws {
        func binary(_ value: [String:Any]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
        }
        let name = "com.apple.mobile.lockdown"
        let response = try binary(["Request":"QueryType", "Type":name])
        XCTAssertEqual(Probe.decode(response), .matched)
        XCTAssertEqual(Probe.decode(response.dropLast()), .invalid)
        XCTAssertEqual(try Probe.decode(binary(["Type":name, "Request":"other"])), .invalid)
        XCTAssertEqual(try Probe.decode(binary(["Type":name, "Error":"InvalidHostID"])), .pairing)
        XCTAssertEqual(try Probe.decode(binary(["Type":name, "extra":[1]])), .invalid)
        XCTAssertEqual(try Probe.decode(binary(["Type":name, "Result":"Failure"])), .invalid)
    }

    func testCorruptFrames() throws {
        let xml = "<plist><dict><key>Type</key><string>com.apple.mobile.lockdown</string></dict></plist>"
        for bad in [xml + "junk", xml + xml, "<!ENTITY x> " + xml,
                    xml.replacingOccurrences(of: "</dict>", with: "<key>Type</key><string>com.apple.mobile.lockdown</string></dict>")] {
            XCTAssertEqual(Probe.decode(Data(bad.utf8)), .invalid)
        }
    }

    func testDuplicatePathAndSocketDiagnostics() {
        var changes = PathChanges<Int>()
        XCTAssertFalse(changes.update(1))
        XCTAssertFalse(changes.update(1))
        XCTAssertTrue(changes.update(2))
        XCTAssertFalse(changes.update(2))
        XCTAssertEqual(ProbeTrace.name(EPIPE), "EPIPE")
        XCTAssertEqual(ProbeTrace.name(ECONNRESET), "ECONNRESET")
    }

    func testLocalFixture() async throws {
        guard let port = ProcessInfo.processInfo.environment["LAB_FIXTURE"] else { throw XCTSkip("Run Tests/local.py") }
        let e = try XCTUnwrap(Endpoint(a.host, port))
        let cases: [(Outcome,String)] = [
            (.invalid, "beforeSend=unexpectedData"),
            (.closedBeforeRequest, "beforeSend=EOF"), (.emptyReply, "header=0/4 EOF"),
            (.pairing, "parse=pairing"),
            (.interrupted, "ECONNRESET"), (.interrupted, "header=2/4 EOF"),
            (.matched, "parse=matched"), (.matched, "parse=matched"),
            (.invalid, "parse=invalid"), (.oversized, "close=oversized"),
            (.interrupted, "body=5/"), (.responseTimeout, "header=0/4"),
            (.cancelled, "close=cancelled"), (.refused, "ECONNREFUSED")
        ]
        for (expected, marker) in cases {
            let trace = ProbeTrace()
            let task = Task.detached {
                Probe.check(e, timeout: 1, trace: trace, writeLimit: expected == .matched ? 7 : Int.max)
            }
            if expected == .cancelled {
                for _ in 0..<100 where !trace.summary.contains("header=0/4") {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                task.cancel()
            }
            let got = await task.value
            XCTAssertEqual(got, expected, trace.summary)
            XCTAssertTrue(trace.summary.contains(marker), trace.summary)
            XCTAssertFalse(trace.summary.contains(e.host))
            XCTAssertFalse(trace.summary.contains("TransportLab"))
            if got == .closedBeforeRequest {
                XCTAssertFalse(trace.summary.contains("sent="))
            }
            if got == .emptyReply {
                XCTAssertEqual(got.level, 2)
                XCTAssertTrue(trace.summary.contains("sent="))
                XCTAssertFalse(trace.summary.contains("parse="))
            }
            if got == .matched {
                XCTAssertTrue(trace.summary.contains("partialWrite"))
                XCTAssertTrue(trace.summary.contains("header=4/4"))
            }
        }
    }
}
