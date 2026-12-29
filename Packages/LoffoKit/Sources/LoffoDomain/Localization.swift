import Foundation

/// All mutations to `value` are serialized through `lock` inside `withLock`.
private final class LockedLocalizationValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

public enum AppLanguagePreference: String, CaseIterable, Sendable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }
}

public enum LoffoLocalization {
    public static let supportedLanguages = ["en", "zh-Hans"]
    public static let defaultsKey = "Loffo.language"

    private struct State: Sendable {
        var preference: AppLanguagePreference
    }

    private static let state = LockedLocalizationValue(State(preference: initialPreference()))

    public static var preference: AppLanguagePreference {
        state.withLock { $0.preference }
    }

    public static func setPreference(_ next: AppLanguagePreference) {
        state.withLock { $0.preference = next }
    }

    public static func resolvedLanguageCode(
        for preference: AppLanguagePreference? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch preference ?? Self.preference {
        case .english:
            return "en"
        case .simplifiedChinese:
            return "zh-Hans"
        case .system:
            let matched = Bundle.preferredLocalizations(
                from: supportedLanguages,
                forPreferences: preferredLanguages
            ).first
            if let matched, supportedLanguages.contains(matched) {
                return matched
            }
            for candidate in preferredLanguages {
                let lower = candidate.lowercased()
                if lower.hasPrefix("zh-hans") || lower == "zh-cn" || lower == "zh-sg" || lower == "zh" {
                    return "zh-Hans"
                }
                if lower.hasPrefix("en") {
                    return "en"
                }
            }
            return "en"
        }
    }

    private static func initialPreference() -> AppLanguagePreference {
        let info = ProcessInfo.processInfo
        let args = info.arguments
        if args.contains("--smoke-zh") {
            return .simplifiedChinese
        }
        if isAutomatedTestOrBenchmarkEnvironment(info: info) {
            return .english
        }
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
            let stored = AppLanguagePreference(rawValue: raw)
        {
            return stored
        }
        return .system
    }

    private static func isAutomatedTestOrBenchmarkEnvironment(info: ProcessInfo) -> Bool {
        let env = info.environment
        if env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
        {
            return true
        }
        let proc = info.processName.lowercased()
        if proc.contains("xctest") || proc.contains("swiftpm-testing") {
            return true
        }
        let args = info.arguments
        if args.contains(where: {
            $0.contains(".xctest")
                || $0.hasSuffix("PackageTests")
                || $0.hasPrefix("--benchmark")
        }) {
            return true
        }
        if args.contains("--smoke-screenshot") && !args.contains("--smoke-zh") {
            return true
        }
        return false
    }
}

/// Native SwiftPM locates resources beside a CLI binary. A packaged macOS app stores them
/// in Contents/Resources; consult that location before evaluating SwiftPM's generated accessor.
package enum LoffoPackageResources {
    private static let subBundleCache = LockedLocalizationValue([String: Bundle]())

    package static func bundle(
        named name: String, in host: Bundle = .main, swiftPM: @autoclosure () -> Bundle
    ) -> Bundle {
        if let url = host.url(forResource: name, withExtension: "bundle"), let bundle = Bundle(url: url) {
            return bundle
        }
        return swiftPM()
    }

    package static func localizedText(
        _ key: String,
        in baseBundle: Bundle,
        languageOverride: String? = nil
    ) -> String {
        let language = languageOverride ?? LoffoLocalization.resolvedLanguageCode()
        let targetBundle =
            localizedSubBundle(in: baseBundle, language: language)
            ?? (language != "en" ? localizedSubBundle(in: baseBundle, language: "en") : nil)
            ?? baseBundle
        return targetBundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    private static func localizedSubBundle(in baseBundle: Bundle, language: String) -> Bundle? {
        let cacheKey = "\(baseBundle.bundlePath)#\(language)"
        if let cached = subBundleCache.withLock({ $0[cacheKey] }) {
            return cached
        }
        // SwiftPM's native llbuild resource bundler lowercases `.lproj` directory names
        // (e.g. `zh-Hans.lproj` -> `zh-hans.lproj`), while CFBundle resource lookup matches
        // cached directory entries case-sensitively even on case-insensitive APFS volumes.
        let lowercased = language.lowercased()
        let candidates = lowercased == language ? [language] : [language, lowercased]
        for candidate in candidates {
            if let url = baseBundle.url(forResource: candidate, withExtension: "lproj"),
                let resolved = Bundle(url: url)
            {
                subBundleCache.withLock { $0[cacheKey] = resolved }
                return resolved
            }
        }
        return nil
    }
}

package enum DomainStrings {
    private static let resources = LoffoPackageResources.bundle(
        named: "LoffoKit_LoffoDomain", swiftPM: .module)

    package static func text(_ key: String, languageOverride: String? = nil) -> String {
        LoffoPackageResources.localizedText(key, in: resources, languageOverride: languageOverride)
    }

    package static func format(_ key: String, _ value: Int, languageOverride: String? = nil) -> String {
        String(format: text(key, languageOverride: languageOverride), value)
    }
}
