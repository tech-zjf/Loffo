import Foundation
import LoffoDomain

enum L10n {
    private static let resources = LoffoPackageResources.bundle(
        named: "LoffoKit_LoffoFeatures", swiftPM: .module)

    static func format(_ key: String, _ count: Int) -> String { String(format: text(key), count) }
    static func format(_ key: String, _ value: String) -> String { String(format: text(key), value) }
    static func text(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: resources)
    }
}
