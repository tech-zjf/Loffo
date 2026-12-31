import Foundation
import LoffoDomain

package enum L10n {
    private static let resources = LoffoPackageResources.bundle(
        named: "LoffoKit_LoffoFeatures", swiftPM: .module)

    package static func format(_ key: String, _ count: Int) -> String {
        String(format: text(key), count)
    }
    package static func format(_ key: String, _ first: Int, _ second: Int) -> String {
        String(format: text(key), first, second)
    }
    package static func format(_ key: String, _ value: String) -> String {
        String(format: text(key), value)
    }
    package static func format(_ key: String, _ first: Int, _ second: String) -> String {
        String(format: text(key), first, second)
    }
    package static func format(_ key: String, _ first: String, _ second: String) -> String {
        String(format: text(key), first, second)
    }
    package static func text(_ key: String, languageOverride: String? = nil) -> String {
        LoffoPackageResources.localizedText(key, in: resources, languageOverride: languageOverride)
    }
}
