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
        guard timeout > 0, timeout <= 3 else { return .configuration }
        let fd = socket(AF_INET, stream, 0)
        guard fd >= 0 else { return connectionError(errno) }
        defer { _ = close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return .configuration }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var one: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return .configuration }
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = endpoint.port.bigEndian
        inet_pton(AF_INET, endpoint.host, &address.sin_addr)
        var deadline = ProcessInfo.processInfo.systemUptime + timeout
        var connected = false
        func wait(_ event: Int32) throws {
            var item = pollfd(fd: fd, events: Int16(event), revents: 0)
            while true {
                if Task.isCancelled { throw Outcome.cancelled }
                let left = deadline - ProcessInfo.processInfo.systemUptime
                guard left > 0 else { throw connected ? Outcome.responseTimeout : Outcome.connectTimeout }
                let status = poll(&item, 1, min(25, Int32(left * 1000) + 1))
                if status > 0 { return }
                if status < 0 && errno != EINTR { throw connected ? Outcome.interrupted : connectionError(errno) }
            }
        }
        func readExactly(_ size: Int) throws -> Data {
            var bytes = [UInt8](repeating: 0, count: size)
            var cursor = 0
            while cursor < size {
                try wait(Int32(POLLIN))
                let n = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress!.advanced(by: cursor), size - cursor, 0) }
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw Outcome.interrupted }
                cursor += n
            }
            return Data(bytes)
        }
        do {
            if Task.isCancelled { return .cancelled }
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if result != 0 {
                guard errno == EINPROGRESS else { return connectionError(errno) }
                try wait(Int32(POLLOUT))
                var error: Int32 = 0
                var size = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0 else { return connectionError(errno) }
                if error != 0 { return connectionError(error) }
            }
            connected = true
            deadline = ProcessInfo.processInfo.systemUptime + timeout
            let body = try PropertyListSerialization.data(fromPropertyList: ["Request":"QueryType","Label":"TransportLab"], format: .xml, options: 0)
            var count = UInt32(body.count).bigEndian
            let frame = withUnsafeBytes(of: &count) { Data($0) } + body
            var sent = 0
            while sent < frame.count {
                try wait(Int32(POLLOUT))
                let n = frame.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: sent), frame.count - sent, sendFlags) }
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { return .interrupted }
                sent += n
            }
            let length = try readExactly(4).reduce(0) { $0 * 256 + Int($1) }
            guard length > 0 else { return .invalid }
            guard length <= limit else { return .oversized }
            return decode(try readExactly(length))
        } catch let error as Outcome { return error }
        catch { return .invalid }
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
