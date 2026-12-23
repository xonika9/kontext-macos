import Foundation

public enum KontextLocalization {
    public static func localized(
        _ key: String,
        bundle: Bundle,
        value: String? = nil
    ) -> String {
        bundle.localizedString(forKey: key, value: value ?? key, table: nil)
    }
}
