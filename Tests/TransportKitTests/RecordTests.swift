import XCTest
@testable import TransportKit

final class RecordTests: XCTestCase {
    let remote: [String: Any] = ["identifier":"fixture", "private_key":Data(repeating:1,count:32),
                                 "public_key":Data(repeating:2,count:32)]
    var classic: [String:Any] {
        var fields: [String:Any] = ["HostID":"fixture","SystemBUID":"fixture"]
        for key in ["RootPrivateKey","HostPrivateKey","RootCertificate","HostCertificate","DeviceCertificate"] {
            fields[key] = Data([1])
        }
        return fields
    }
    func encode(_ fields: [String:Any], _ format: PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: fields, format: format, options: 0)
    }
    func testShapes() throws {
        XCTAssertEqual(RecordKind.inspect(try encode(remote, .xml)), .remote)
        XCTAssertEqual(RecordKind.inspect(try encode(classic)), .classic)
        XCTAssertEqual(RecordKind.inspect(try encode(remote.merging(classic){a,_ in a})), .combined)
    }
    func testReject() throws {
        for input in [Data(), Data(repeating:1,count:RecordKind.limit+1), try encode(["identifier":"x"]),
                      try encode(remote.merging(["alt_irk":Data([0])]){_,b in b}),
                      try encode(remote.merging(["Version":99]){_,b in b}),
                      try encode(remote.merging(["public_key":Data()]){_,b in b}),
                      try encode(classic.merging(["private_key":Data()]){_,b in b})] {
            XCTAssertNil(RecordKind.inspect(input))
        }
    }
}
