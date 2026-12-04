import Foundation
import LoffoDomain
import Testing

@testable import LoffoSyntax

private struct SyntaxLanguageFixture: Sendable {
    let filename: String
    let text: String
    let expected: [(String, SyntaxKind)]

    static let expanded = [
        Self(
            filename: "main.go",
            text: """
                // 汉😀
                package main
                func render(name string) string {
                    return fmt.Sprintf("%s:%d", name, 42)
                }
                """,
            expected: [
                ("package", .keyword), ("// 汉😀", .comment), ("string", .type), ("name", .parameter),
                ("Sprintf", .functionCall), ("42", .number), ("\"%s:%d\"", .string),
            ]),
        Self(
            filename: "settings.yaml",
            text: "name: \"widget\"\ncount: 23\nactive: true\n# detail\n",
            expected: [
                ("name", .property), ("\"widget\"", .string), ("23", .number), ("true", .constant),
                ("# detail", .comment),
            ]),
        Self(
            filename: "workspace.toml",
            text: "[editor]\nname = \"widget\"\ncount = 23\nactive = true\n# detail\n",
            expected: [
                ("editor", .property), ("\"widget\"", .string), ("23", .number), ("true", .constant),
                ("# detail", .comment),
            ]),
        Self(
            filename: "index.html",
            text: "<!-- 汉😀 --><article data-name=\"card\">Plain text</article>\n",
            expected: [
                ("<!-- 汉😀 -->", .comment), ("article", .markup), ("data-name", .property),
                ("card", .string),
            ]),
        Self(
            filename: "base.css",
            text: "/* hint */\n@media screen { article { margin: 12px; color: #ffaa00; } }\n",
            expected: [
                ("/* hint */", .comment), ("@media", .keyword), ("article", .markup),
                ("margin", .property), ("12px", .number), ("#ffaa00", .string),
            ]),
        Self(
            filename: "theme.scss",
            text: "$accent: #fa0;\n@mixin tone { color: $accent; }\n.card { @include tone; padding: 2px; }\n",
            expected: [
                ("$accent", .property), ("@mixin", .keyword), ("@include", .keyword), ("color", .property),
                ("2px", .number),
            ]),
        Self(
            filename: "theme.less",
            text:
                "@accent: #fa0;\n.tone(@radius) { border-radius: @radius; }\n.card { .tone(2px); color: @accent; }\n",
            expected: [
                ("@accent", .property), ("@radius", .property), ("border-radius", .property),
                ("2px", .number),
            ]),
        Self(
            filename: "index.php",
            text:
                "<?php\nclass Formatter { public function run(): string { return sprintf('x%d', 42); } }\n// detail\n",
            expected: [
                ("<?php", .markup), ("class", .keyword), ("Formatter", .type), ("string", .type),
                ("sprintf", .functionCall), ("'x%d'", .string), ("42", .number), ("// detail", .comment),
            ]),
        Self(
            filename: "reader.pyi",
            text: "def render(value: str):\n    return f\"汉😀{value}\"  # hint\ncount = 42\n",
            expected: [
                ("def", .keyword), ("str", .type), ("汉😀", .string), ("# hint", .comment), ("42", .number),
            ]),
    ]
}

@Test func treeSyntaxRunsOnItsDedicatedSerialExecutor() async throws {
    let syntax = TreeSyntax()
    #expect(await syntax.diagnosticRunsOnDedicatedExecutor)
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: "/workspace/reading.swift"), version: 1,
        text: "let answer = 42\n")
    let result = await syntax.highlightsWithStatus(for: snapshot)
    #expect(!result.spans.isEmpty)
    #expect(await syntax.diagnosticRunsOnDedicatedExecutor)
}

@Test(arguments: SyntaxLanguageFixture.expanded)
private func frameworkLanguageFixturesUseNativeQueries(fixture: SyntaxLanguageFixture) async {
    let syntax = TreeSyntax()
    let snapshot = TextSnapshot(
        url: URL(fileURLWithPath: "/\(fixture.filename)"), version: 1, text: fixture.text)
    let highlights = await syntax.highlightsWithStatus(for: snapshot)
    #expect(!highlights.isLimited, "\(fixture.filename)")
    let source = fixture.text as NSString
    for (token, kind) in fixture.expected {
        let range = source.range(of: token)
        #expect(
            range.location != NSNotFound
                && highlights.spans.contains {
                    $0.kind == kind && NSIntersectionRange($0.range, range).length > 0
                }, "\(fixture.filename) did not color \(token) as \(kind)")
    }
    #expect(await syntax.retainedQueryCount == 1)
}
