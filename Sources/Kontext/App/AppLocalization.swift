import Foundation
import KontextCore

func appLocalized(_ key: String, fallback: String) -> String {
    KontextLocalization.localized(key, bundle: .main, value: fallback)
}
