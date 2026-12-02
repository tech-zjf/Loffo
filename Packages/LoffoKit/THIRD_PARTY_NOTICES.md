# Third-party notices

Loffo links the Tree-sitter runtime and grammars for TypeScript and TSX, Swift, Rust, Java, JSON, Markdown, Go, YAML, TOML, HTML, CSS, Python, PHP and Less. SwiftPM records their revisions in [Package.resolved](Package.resolved). The vendored [SCSS](Sources/LoffoSyntax/Vendor/TreeSitterSCSS/SOURCE.md) and [Vue](Sources/LoffoSyntax/Vendor/TreeSitterVue/SOURCE.md) parsers record their source revisions alongside the C files. These projects use the MIT license. The runtime also contains ICU headers and a portable endian conversion header with separate notices.

The TypeScript and TSX grammars extend tree-sitter-javascript 0.23.1. The Vue grammar extends tree-sitter-html, and the SCSS and Less grammars extend tree-sitter-css. The bundled notices also credit these base grammars.

Loffo adapts highlight queries from the corresponding grammar projects. The Markdown block query derives from the tree-sitter-markdown query, which credits nvim-treesitter. Loffo maps its captures to local heading, marker and code roles. The nvim-treesitter project distributes its queries under Apache License 2.0.

The [complete upstream license texts and source revisions](Sources/LoffoSyntax/SyntaxQueries/ThirdPartyGrammars.txt) ship in the app’s `LoffoKit_LoffoSyntax.bundle`, inside `Contents/Resources`. [Loffo’s license](../../LICENSE) ships in `Contents/Resources/LICENSE`.
