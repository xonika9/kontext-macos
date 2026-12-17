import Foundation

public enum KontextLocalization {
    /// Resolves a localized string from an explicitly supplied bundle.
    /// Both the host app and the sandboxed Finder Sync appex own `.lproj` resources;
    /// `Bundle.module` is intentionally never used.
    public static func localized(
        _ key: String,
        bundle: Bundle,
        value: String? = nil,
        comment: String = ""
    ) -> String {
        _ = comment
        return bundle.localizedString(forKey: key, value: value ?? key, table: nil)
    }
}
