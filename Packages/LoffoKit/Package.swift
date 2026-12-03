// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LoffoKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(
            name: "LoffoKit",
            targets: [
                "LoffoDomain", "LoffoProcessing", "LoffoDocument", "LoffoSyntax", "LoffoDiff",
                "LoffoInfrastructure",
                "LoffoFeatures",
                "LoffoEditorUI",
            ])
    ],
    dependencies: [
        .package(url: "https://github.com/tree-sitter/tree-sitter", exact: "0.25.10"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-typescript", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-rust", exact: "0.24.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-java", exact: "0.23.5"),
        .package(
            url: "https://github.com/alex-pinkus/tree-sitter-swift", exact: "0.7.3-with-generated-files"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json", exact: "0.24.8"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-markdown", exact: "0.5.4"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-go", exact: "0.25.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-yaml", exact: "0.7.0"),
        .package(url: "https://github.com/tree-sitter-grammars/tree-sitter-toml", exact: "0.7.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-html", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-css", exact: "0.23.2"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-python", exact: "0.23.6"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-php", exact: "0.25.2"),
        .package(
            url: "https://github.com/jimliang/tree-sitter-less",
            revision: "e5ae6245f841b5778c79ac93b28fa4f56b679c5d"),
    ],
    targets: [
        .target(name: "LoffoDomain", exclude: ["Localization"], resources: [.process("Resources")]),
        .target(name: "LoffoProcessing", dependencies: ["LoffoDomain"]),
        .target(
            name: "TreeSitterVue", path: "Sources/LoffoSyntax/Vendor/TreeSitterVue",
            exclude: ["LICENSE", "SOURCE.md"],
            sources: ["src/parser.c", "src/scanner.c"],
            cSettings: [.headerSearchPath("src")]),
        .target(
            name: "TreeSitterSCSS", path: "Sources/LoffoSyntax/Vendor/TreeSitterSCSS",
            exclude: ["LICENSE", "SOURCE.md"],
            sources: ["src/parser.c", "src/scanner.c"],
            cSettings: [.headerSearchPath("src")]),
        .target(name: "LoffoDocument", dependencies: ["LoffoDomain", "LoffoProcessing"]),
        .target(
            name: "LoffoSyntax",
            dependencies: [
                "LoffoDomain", "LoffoProcessing", "TreeSitterVue", "TreeSitterSCSS",
                .product(name: "TreeSitter", package: "tree-sitter"),
                .product(name: "TreeSitterTypeScript", package: "tree-sitter-typescript"),
                .product(name: "TreeSitterRust", package: "tree-sitter-rust"),
                .product(name: "TreeSitterJava", package: "tree-sitter-java"),
                .product(name: "TreeSitterSwift", package: "tree-sitter-swift"),
                .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
                .product(name: "TreeSitterMarkdown", package: "tree-sitter-markdown"),
                .product(name: "TreeSitterGo", package: "tree-sitter-go"),
                .product(name: "TreeSitterYAML", package: "tree-sitter-yaml"),
                .product(name: "TreeSitterTOML", package: "tree-sitter-toml"),
                .product(name: "TreeSitterHTML", package: "tree-sitter-html"),
                .product(name: "TreeSitterCSS", package: "tree-sitter-css"),
                .product(name: "TreeSitterPython", package: "tree-sitter-python"),
                .product(name: "TreeSitterPHP", package: "tree-sitter-php"),
                .product(name: "TreeSitterLESS", package: "tree-sitter-less"),
            ],
            exclude: ["Vendor"], resources: [.process("SyntaxQueries")]),
        .target(name: "LoffoDiff", dependencies: ["LoffoDomain", "LoffoProcessing"]),
        .target(
            name: "LoffoInfrastructure", dependencies: ["LoffoDomain", "LoffoDocument", "LoffoProcessing"]),
        .target(name: "LoffoDesignSystem"),
        .target(
            name: "LoffoEditorUI", dependencies: ["LoffoDomain", "LoffoProcessing", "LoffoDesignSystem"]),
        .target(
            name: "LoffoFeatures",
            dependencies: ["LoffoDomain", "LoffoProcessing", "LoffoEditorUI", "LoffoDesignSystem"],
            exclude: ["Localization"], resources: [.process("Resources")]),
        .testTarget(
            name: "LoffoKitTests",
            dependencies: [
                "LoffoDomain", "LoffoProcessing", "LoffoDocument", "LoffoSyntax", "LoffoDiff",
                "LoffoInfrastructure",
                "LoffoFeatures",
                "LoffoEditorUI",
            ],
            resources: [.process("Fixtures")]),
    ]
)
