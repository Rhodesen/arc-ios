import Foundation

/// Structural classification only. Does not attest keys, device or producer.
enum RecordKind: String {
    case classic = "Lockdown", remote = "RPPairing", combined = "Lockdown + RPPairing"
    static let limit = 128 * 1024

    static func inspect(_ input: Data) -> RecordKind? {
        guard !input.isEmpty, input.count <= limit else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let fields = try? PropertyListSerialization.propertyList(from: input, options: [], format: &format) as? [String:Any],
              format == .xml || format == .binary,
              !fields.keys.contains(where: { $0.lowercased().contains("version") }) else { return nil }
        func text(_ key: String) -> Bool {
            guard let value = fields[key] as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let keys = ["RootPrivateKey","HostPrivateKey","RootCertificate","HostCertificate","DeviceCertificate"]
        let hasClassic = (keys + ["HostID","SystemBUID"]).contains { fields[$0] != nil }
        let hasRemote = ["identifier","public_key","private_key","alt_irk"].contains { fields[$0] != nil }
        if hasClassic {
            guard text("HostID"), text("SystemBUID"),
                  keys.allSatisfy({ (fields[$0] as? Data)?.isEmpty == false }) else { return nil }
        }
        if hasRemote {
            guard text("identifier"), (fields["public_key"] as? Data)?.count == 32,
                  (fields["private_key"] as? Data)?.count == 32,
                  fields["alt_irk"] == nil || (fields["alt_irk"] as? Data)?.count == 16 else { return nil }
            return hasClassic ? .combined : .remote
        }
        return hasClassic ? .classic : nil
    }
}
