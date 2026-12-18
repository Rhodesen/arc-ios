import Foundation

/// Automatic system-language localization helper (`en.lproj` + `zh-Hans.lproj`).
/// Uses English development keys so any fallback language remains clean and readable,
/// while Simplified Chinese iOS devices automatically resolve `zh-Hans.lproj/Localizable.strings`.
@inline(__always)
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

@inline(__always)
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    return String(format: format, locale: Locale.current, arguments: args)
}
