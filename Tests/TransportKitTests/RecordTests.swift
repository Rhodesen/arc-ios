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

extension RecordTests {
    func testLocalBytesAndMissingFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try ImportFile.read(url))
        let data = try encode(remote)
        try data.write(to: url)
        defer { do { try FileManager.default.removeItem(at:url) } catch { XCTFail("cleanup") } }
        XCTAssertEqual(try ImportFile.read(url), data)
        try Data(repeating: 0, count: RecordKind.limit+1).write(to:url)
        XCTAssertThrowsError(try ImportFile.read(url))
        try Data().write(to:url)
        XCTAssertThrowsError(try ImportFile.read(url))
    }
    func testCloudPolicy() throws {
        XCTAssertThrowsError(try ImportFile.checkCloud(ubiquitous:true, downloaded:false))
        XCTAssertNoThrow(try ImportFile.checkCloud(ubiquitous:true, downloaded:true))
        XCTAssertNoThrow(try ImportFile.checkCloud(ubiquitous:false, downloaded:false))
    }
    func testProcessingAndStorage() throws {
        var saved = 0
        func run(_ data:Data) throws {
            try ImportFile.process(data, report:{ _ in }, save:{ _ in saved += 1 })
        }
        XCTAssertThrowsError(try run(Data("invalid".utf8)))
        XCTAssertThrowsError(try run(encode(["fixture":true])))
        XCTAssertEqual(saved,0)
        let input = try encode(remote)
        XCTAssertThrowsError(try ImportFile.process(input, report:{ _ in }, save:{ _ in throw ImportFailure.storage }))
        try run(input)
        try run(input)
        XCTAssertEqual(saved,2)
    }
}

extension RecordTests {
    func testDocumentBoundary() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let tmp = root.appendingPathComponent("tmp")
        let docs = root.appendingPathComponent("tmp-other")
        try fm.createDirectory(at:tmp, withIntermediateDirectories:true)
        defer { do { try fm.removeItem(at:root) } catch { XCTFail("Fixture cleanup") } }
        try fm.createDirectory(at:docs, withIntermediateDirectories:true)
        let payload = try encode(remote)
        for ext in ["plist","XML","mobiledevicepairing","mobiledevicepair"] {
            let url = docs.appendingPathComponent("sample." + ext)
            try payload.write(to:url)
            XCTAssertEqual(try ImportFile.readDocument(url),payload)
            XCTAssertFalse(ImportFile.removable(url, picker:true, temporary:tmp))
        }
        let copy = tmp.appendingPathComponent("sample.plist")
        try payload.write(to:copy)
        XCTAssertTrue(ImportFile.removable(copy, picker:true, temporary:tmp))
        XCTAssertFalse(ImportFile.removable(copy, picker:false, temporary:tmp))
        let link = tmp.appendingPathComponent("link.plist")
        try fm.createSymbolicLink(at:link, withDestinationURL:copy)
        XCTAssertThrowsError(try ImportFile.readDocument(link))
        XCTAssertFalse(ImportFile.removable(link, picker:true, temporary:tmp))
        XCTAssertThrowsError(try ImportFile.readDocument(tmp))
        for url in [URL(string:"https://example.invalid/file.plist")!, URL(string:"file://example.invalid/file.plist")!, tmp.appendingPathComponent("sample.ipa")] {
            XCTAssertFalse(ImportFile.accepts(url))
        }
    }
}
