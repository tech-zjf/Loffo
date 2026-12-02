import Foundation

/// Native SwiftPM locates resources beside a CLI binary. A packaged macOS app stores them
/// in Contents/Resources; consult that location before evaluating SwiftPM's generated accessor.
package enum LoffoPackageResources {
    package static func bundle(
        named name: String, in host: Bundle = .main, swiftPM: @autoclosure () -> Bundle
    ) -> Bundle {
        if let url = host.url(forResource: name, withExtension: "bundle"), let bundle = Bundle(url: url) {
            return bundle
        }
        return swiftPM()
    }
}

enum DomainStrings {
    private static let resources = LoffoPackageResources.bundle(
        named: "LoffoKit_LoffoDomain", swiftPM: .module)

    static func text(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), bundle: resources)
    }
}
