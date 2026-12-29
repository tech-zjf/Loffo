import Foundation

/// Pure, zero-I/O blast-radius classification for changed repository paths.
/// Helps reviewers triage high-risk configuration and core logic edits ahead of tests and docs.
public enum ChangeTriageCategory: String, CaseIterable, Sendable, Equatable, Identifiable {
    case config
    case core
    case assets
    case docs
    case tests

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .config: "Config"
        case .core: "Core"
        case .assets: "Assets"
        case .docs: "Docs"
        case .tests: "Tests"
        }
    }

    public var shortBadge: String? {
        switch self {
        case .config: "CFG"
        case .tests: "TEST"
        case .docs: "DOC"
        case .assets: "ASSET"
        case .core: nil
        }
    }

    public var riskOrder: Int {
        switch self {
        case .config: 0
        case .core: 1
        case .assets: 2
        case .docs: 3
        case .tests: 4
        }
    }

    private static let assetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "icns", "heic", "heif",
        "pdf", "mp4", "mov", "m4v", "mp3", "wav", "ttf", "otf", "woff", "woff2",
    ]

    private static let docExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "rst", "txt", "adoc",
    ]

    private static let configExtensions: Set<String> = [
        "json", "jsonc", "yaml", "yml", "toml", "plist", "entitlements", "xcconfig",
        "sql", "prisma", "graphql", "proto", "env", "ini", "cfg", "conf", "lock", "resolved",
    ]

    private static let configExactNames: Set<String> = [
        "package.swift", "package.resolved", "dockerfile", "docker-compose.yml",
        "docker-compose.yaml", "makefile", "cmakelists.txt", "cargo.toml", "cargo.lock",
        "go.mod", "go.sum", "pyproject.toml", "requirements.txt", "gemfile",
        ".gitignore", ".gitattributes", ".swift-format", ".eslintrc", ".prettierrc",
    ]

    public static func classify(path: String) -> Self {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let lower = normalized.lowercased()
        let components = lower.split(separator: "/")
        let filename = components.last.map(String.init) ?? lower
        let ext = (filename as NSString).pathExtension

        // 1. Tests & test fixtures
        if components.contains(where: {
            $0 == "tests" || $0 == "test" || $0 == "__tests__" || $0 == "specs"
                || $0.hasSuffix("tests")
        })
            || filename.hasPrefix("test_")
            || filename.hasPrefix("test-")
            || filename.contains(".test.")
            || filename.contains(".spec.")
            || filename.contains("_test.")
            || (filename.hasSuffix("tests.\(ext)") && !ext.isEmpty)
            || (filename.hasSuffix("test.\(ext)") && !ext.isEmpty)
        {
            return .tests
        }

        // 2. Media & binary assets
        if !ext.isEmpty && assetExtensions.contains(ext) {
            return .assets
        }
        if components.contains("xcassets") || lower.contains(".xcassets/") {
            return .assets
        }

        // 3. Documentation
        if (!ext.isEmpty && docExtensions.contains(ext))
            || components.first == "docs"
            || filename.hasPrefix("license")
            || filename.hasPrefix("readme")
            || filename.hasPrefix("changelog")
        {
            return .docs
        }

        // 4. Configuration, schemas, CI/CD, and build manifests
        if configExactNames.contains(filename)
            || (!ext.isEmpty && configExtensions.contains(ext))
            || lower.hasPrefix(".github/")
            || lower.hasPrefix("packaging/")
            || filename.hasPrefix("dockerfile")
            || filename.hasPrefix(".env")
        {
            return .config
        }

        // 5. Core implementation source
        return .core
    }
}
