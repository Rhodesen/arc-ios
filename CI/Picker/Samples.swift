import Foundation

enum Samples {
    static func data(_ name: String) -> Data {
        #if PARSE
        if name != "Example.txt" && name != "Broken.xml" {
            let fake = Data(repeating:0,count:32).base64EncodedString()
            return Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>identifier</key><string>synthetic</string>
            <key>private_key</key><data>\(fake)</data>
            <key>public_key</key><data>\(fake)</data>
            </dict></plist>
            """.utf8)
        }
        #endif
        return Data((name == "Example.txt" ? "ControlSampleABC" : "ArcaSampleBytes!").utf8)
    }
}
