import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(Darwin)
import Darwin
private let stream = SOCK_STREAM
private let sendFlags: Int32 = 0
#else
import Glibc
private let stream = Int32(SOCK_STREAM.rawValue)
private let sendFlags = Int32(MSG_NOSIGNAL)
#endif

/// Per attempt, never shared between endpoints. Only fixed labels and counts are stored.
final class ProbeTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var entries = [String]()
    var summary: String {
        lock.lock()
        defer { lock.unlock() }
        return entries.joined(separator: " ")
    }

    fileprivate func mark(_ entry: String, replacing prefix: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let prefix, entries.last?.hasPrefix(prefix) == true { entries.removeLast() }
        entries.append(entry)
    }

    static func name(_ code: Int32) -> String {
        switch code {
        case ECONNRESET: return "ECONNRESET"
        case EPIPE: return "EPIPE"
        case ECONNREFUSED: return "ECONNREFUSED"
        case ENOTCONN: return "ENOTCONN"
        case ETIMEDOUT: return "ETIMEDOUT"
        case EHOSTUNREACH: return "EHOSTUNREACH"
        case ENETUNREACH: return "ENETUNREACH"
        case EPERM: return "EPERM"
        case EACCES: return "EACCES"
        case EBADF: return "EBADF"
        default: return "errno"
        }
    }
}

/// A single read-only type check. No identity, pairing or service operations.
public enum Probe {
    static let limit = 65536
    static func decode(_ data: Data) -> Outcome {
        guard data.count <= limit else { return .oversized }
        if data.starts(with: "bplist00".utf8) {
            // Limit the object table before decoding an untrusted binary plist.
            guard data.count >= 40 else { return .invalid }
            let trailer = data.suffix(32)
            let objects = trailer.dropFirst(8).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard (3...33).contains(objects),
                  let fields = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String:String],
                  fields.count <= 16 else { return .invalid }
            return validate(fields)
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.contains("<!ENTITY"), !text.contains("\0"),
              text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</plist>") else { return .invalid }
        let parser = XMLParser(data: data)
        let shape = TypeReply()
        parser.delegate = shape
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, shape.done else { return .invalid }
        return validate(shape.fields)
    }

    private static func validate(_ dict: [String:String]) -> Outcome {
        if let error = dict["Error"], ["InvalidHostID", "PairingDialogResponsePending"].contains(error) {
            return .pairing
        }
        guard dict["Error"] == nil, dict["Result"] == nil || dict["Result"] == "Success", dict["Type"] == "com.apple.mobile.lockdown",
              dict["Request"] == nil || dict["Request"] == "QueryType" else { return .invalid }
        return .matched
    }

    static func connectionError(_ code: Int32) -> Outcome {
        switch code {
        case ECONNREFUSED: return .refused
        case EACCES, EPERM: return .permission
        case ETIMEDOUT: return .connectTimeout
        case EAFNOSUPPORT, EPROTONOSUPPORT: return .unsupported
        case EADDRINUSE: return .portBusy
        default: return .unreachable
        }
    }

    /// Called off the UI thread. Use one absolute budget per phase, including partial I/O.
    public static func check(_ endpoint: Endpoint, timeout: TimeInterval = 3) -> Outcome {
        check(endpoint, timeout: timeout, trace: ProbeTrace())
    }

    static func check(_ endpoint: Endpoint, timeout: TimeInterval = 3, trace: ProbeTrace,
                      writeLimit: Int = .max) -> Outcome {
        let outcome = exchange(endpoint, timeout: timeout, trace: trace, writeLimit: writeLimit)
        trace.mark("close=\(outcome.rawValue)")
        return outcome
    }

    private static func exchange(_ endpoint: Endpoint, timeout: TimeInterval, trace: ProbeTrace,
                                 writeLimit: Int) -> Outcome {
        guard timeout > 0, timeout <= 3, writeLimit > 0 else { return .configuration }
        var connected = false
        func failure(_ code: Int32) -> Outcome {
            trace.mark("\(ProbeTrace.name(code))(\(code))")
            return connected ? .interrupted : connectionError(code)
        }
        trace.mark("connect=start")
        let fd = socket(AF_INET, stream, 0)
        guard fd >= 0 else { return failure(errno) }
        defer { if close(fd) < 0 { trace.mark("closeErrno=\(errno)") } }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return failure(errno) }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return failure(errno) }
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = endpoint.port.bigEndian
        inet_pton(AF_INET, endpoint.host, &address.sin_addr)
        var deadline = ProcessInfo.processInfo.systemUptime + timeout
        func wait(_ event: Int32) throws {
            var item = pollfd(fd: fd, events: Int16(event), revents: 0)
            while true {
                if Task.isCancelled { throw Outcome.cancelled }
                let left = deadline - ProcessInfo.processInfo.systemUptime
                guard left > 0 else { throw connected ? Outcome.responseTimeout : Outcome.connectTimeout }
                let status = poll(&item, 1, min(25, Int32(left * 1000) + 1))
                if status > 0 {
                    if Task.isCancelled { throw Outcome.cancelled }
                    if item.revents & Int16(POLLNVAL) != 0 { throw failure(EBADF) }
                    // HUP can coexist with buffered data. Drain it before treating recv == 0 as EOF.
                    if item.revents & Int16(event | Int32(POLLHUP) | Int32(POLLERR)) != 0 { return }
                }
                if status < 0 {
                    let code = errno
                    if code != EINTR { throw failure(code) }
                }
            }
        }
        func readExactly(_ size: Int, stage: String) throws -> Data {
            trace.mark("\(stage)=0/\(size)")
            var bytes = [UInt8](repeating: 0, count: size)
            var cursor = 0
            while cursor < size {
                try wait(Int32(POLLIN))
                let (n, code) = bytes.withUnsafeMutableBytes { buffer in
                    let n = recv(fd, buffer.baseAddress!.advanced(by: cursor), size - cursor, 0)
                    return (n, n < 0 ? errno : 0)
                }
                if n < 0 {
                    if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { continue }
                    throw failure(code)
                }
                if n == 0 {
                    trace.mark("EOF")
                    throw stage == "header" && cursor == 0 ? Outcome.emptyReply : Outcome.interrupted
                }
                cursor += n
                trace.mark("\(stage)=\(cursor)/\(size)", replacing: stage + "=")
            }
            return Data(bytes)
        }
        do {
            if Task.isCancelled { return .cancelled }
            let (result, connectCode) = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    let rc = connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    return (rc, rc < 0 ? errno : 0)
                }
            }
            if result != 0 {
                guard connectCode == EINPROGRESS || connectCode == EINTR else { return failure(connectCode) }
                try wait(Int32(POLLOUT))
                var error: Int32 = 0
                var size = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 else { return failure(errno) }
                if error != 0 { return failure(error) }
            }
            connected = true
            trace.mark("connect=ok")
            // D2: keep the same request and endpoint. Observe whether the stream
            // closes before any application data is sent. Never consume a greeting.
            let until = ProcessInfo.processInfo.systemUptime + min(0.150, timeout)
            var item = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while true {
                if Task.isCancelled { return .cancelled }
                let left = until - ProcessInfo.processInfo.systemUptime
                if left <= 0 { break }
                let ready = poll(&item, 1, min(25, Int32(left * 1000) + 1))
                if ready < 0 {
                    let code = errno
                    if code == EINTR { continue }
                    trace.mark("beforeSend=error")
                    return failure(code)
                }
                if ready == 0 { continue }
                var byte: UInt8 = 0
                let n = recv(fd, &byte, 1, Int32(MSG_PEEK))
                if n == 0 {
                    trace.mark("beforeSend=EOF")
                    return .closedBeforeRequest
                }
                if n < 0 {
                    let code = errno
                    if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { continue }
                    trace.mark("beforeSend=error")
                    return failure(code)
                }
                trace.mark("beforeSend=unexpectedData")
                return .invalid
            }
            trace.mark("beforeSend=quiet")
            deadline = ProcessInfo.processInfo.systemUptime + timeout
            let body = try PropertyListSerialization.data(fromPropertyList: ["Request":"QueryType","Label":"TransportLab"], format: .xml, options: 0)
            var count = UInt32(body.count).bigEndian
            let frame = withUnsafeBytes(of: &count) { Data($0) } + body
            trace.mark("xml=\(body.count)")
            var sent = 0
            trace.mark("sent=0/\(frame.count)")
            while sent < frame.count {
                try wait(Int32(POLLOUT))
                let (n, code) = frame.withUnsafeBytes { buffer in
                    let n = send(fd, buffer.baseAddress!.advanced(by: sent), min(writeLimit, frame.count - sent), sendFlags)
                    return (n, n < 0 ? errno : 0)
                }
                if n < 0 {
                    if code == EINTR || code == EAGAIN || code == EWOULDBLOCK { continue }
                    return failure(code)
                }
                guard n > 0 else { trace.mark("zeroWrite"); return .interrupted }
                if sent == 0 && n < frame.count { trace.mark("partialWrite") }
                sent += n
                trace.mark("sent=\(sent)/\(frame.count)", replacing: "sent=")
            }
            let length = try readExactly(4, stage: "header").reduce(0) { $0 * 256 + Int($1) }
            guard length > 0 else { trace.mark("length=0"); return .invalid }
            guard length <= limit else { trace.mark("length=overLimit"); return .oversized }
            let data = try readExactly(length, stage: "body")
            if Task.isCancelled { return .cancelled }
            let parsed = decode(data)
            trace.mark("parse=\(parsed.rawValue)")
            return parsed
        } catch let error as Outcome { return error }
        catch { trace.mark("xml=failed"); return .invalid }
    }
}

/// Accept a single shallow XML plist dictionary. Never deserialize arbitrary object graphs.
private final class TypeReply: NSObject, XMLParserDelegate {
    private var stack: [String] = []
    private var key: String?
    private var value = ""
    private(set) var fields: [String:String] = [:]
    private(set) var done = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String:String]) {
        switch (stack.count, name) {
        case (0, "plist") where !done: break
        case (1, "dict") where !done: break
        case (2, "key") where key == nil && fields.count < 16: break
        case (2, "string") where key != nil: break
        default: return parser.abortParsing()
        }
        value = ""
        stack.append(name)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if stack.count == 3 { value += string }
        else if !string.allSatisfy({ $0.isWhitespace }) { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard stack.popLast() == name else { return parser.abortParsing() }
        switch name {
        case "key":
            guard !value.isEmpty, fields[value] == nil else { return parser.abortParsing() }
            key = value
        case "string":
            guard let key else { return parser.abortParsing() }
            fields[key] = value
            self.key = nil
        case "dict":
            guard key == nil else { return parser.abortParsing() }
            done = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { parser.abortParsing() }
}
