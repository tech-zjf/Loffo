import Foundation
import TreeSitterCSS
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJSON
import TreeSitterJava
import TreeSitterLESS
import TreeSitterMarkdown
import TreeSitterPHP
import TreeSitterPython
import TreeSitterRust
import TreeSitterSCSS
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterVue
import TreeSitterYAML

/// Language registration stores no parser or compiled query. A worker opens only the selected grammar.
enum SyntaxGrammar: String {
    case typescript, tsx, json, markdown, swift, rust, java, python
    case go, yaml, toml, html, css, scss, less, php, vue

    var queryResources: [String] {
        switch self {
        case .tsx: ["typescript", "tsx"]
        case .css, .scss, .less: ["stylesheet", rawValue]
        default: [rawValue]
        }
    }

    var language: OpaquePointer? {
        switch self {
        case .typescript: tree_sitter_typescript()
        case .tsx: tree_sitter_tsx()
        case .json: tree_sitter_json()
        case .markdown: tree_sitter_markdown()
        case .swift: tree_sitter_swift()
        case .rust: tree_sitter_rust()
        case .java: tree_sitter_java()
        case .python: tree_sitter_python()
        case .go: tree_sitter_go()
        case .yaml: tree_sitter_yaml()
        case .toml: tree_sitter_toml()
        case .html: tree_sitter_html()
        case .css: tree_sitter_css()
        case .scss: tree_sitter_scss()
        case .less: tree_sitter_less()
        case .php: tree_sitter_php()
        case .vue: tree_sitter_vue()
        }
    }

    static func forFile(_ url: URL) -> Self? {
        switch url.pathExtension.lowercased() {
        case "ts", "mts", "cts": .typescript
        case "js", "mjs", "cjs", "tsx", "jsx": .tsx
        case "json", "jsonc": .json
        case "md", "markdown", "mdown", "mkd": .markdown
        case "swift": .swift
        case "rs": .rust
        case "java": .java
        case "py", "pyi": .python
        case "go": .go
        case "yaml", "yml": .yaml
        case "toml": .toml
        case "html", "htm": .html
        case "css": .css
        case "scss": .scss
        case "less": .less
        case "php", "phtml": .php
        case "vue": .vue
        default: nil
        }
    }
}
