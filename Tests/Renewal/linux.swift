// Linux-only adapter for synthetic fixtures. Apple builds use CryptoKit.
import Glibc
struct SHA256 {
    var bytes = Data()
    mutating func update(data: Data) { bytes.append(data) }
    func finalize() -> [UInt8] {
        typealias Digest = @convention(c) (UnsafeRawPointer?, Int, UnsafeMutablePointer<UInt8>) -> UnsafeMutablePointer<UInt8>?
        let lib = dlopen("libcrypto.so.3", RTLD_NOW)!
        defer { dlclose(lib) }
        let hash = unsafeBitCast(dlsym(lib, "SHA256")!, to: Digest.self)
        var output = [UInt8](repeating: 0, count: 32)
        _ = bytes.withUnsafeBytes { hash($0.baseAddress, bytes.count, &output) }
        return output
    }
    static func hash(data: Data) -> [UInt8] { SHA256(bytes: data).finalize() }
}
