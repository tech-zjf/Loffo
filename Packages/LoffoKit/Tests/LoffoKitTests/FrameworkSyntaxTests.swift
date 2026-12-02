import Foundation
import LoffoDomain
import LoffoSyntax
import Testing

@Test(arguments: ["app/page.js", "app/page.tsx", "components/Card.jsx"])
func reactAndNextPagesHighlightJSXTagsPropsAndExpressions(path: String) async {
    let source = """
        "use client";
        export default function Page() {
          return (
            <main className="featured">
              <UI.Card tabIndex={37} />
            </main>
          );
        }
        """
    let result = await frameworkHighlights(source, at: path)
    #expect(!result.isLimited)
    #expect(containsSpan("main", .type, source: source, result: result))
    #expect(containsSpan("main", .type, source: source, result: result, options: .backwards))
    #expect(containsSpan("UI.Card", .type, source: source, result: result))
    #expect(containsSpan("className", .property, source: source, result: result))
    #expect(containsSpan("tabIndex", .property, source: source, result: result))
    #expect(containsSpan("37", .number, source: source, result: result))
    #expect(containsSpan("\"featured\"", .string, source: source, result: result))
    #expect(containsSpan("export", .keyword, source: source, result: result))
}

@Test(arguments: ["next.config.js", "next.config.mjs", "server.cjs"])
func javascriptModuleFilesKeepRegularSyntax(path: String) async {
    let exportStatement = path.hasSuffix(".cjs") ? "module.exports =" : "export default"
    let source = """
        const enabled = 3 < 5;
        \(exportStatement) { reactStrictMode: enabled, pageExtensions: ["tsx"] };
        """
    let result = await frameworkHighlights(source, at: path)
    #expect(!result.isLimited)
    #expect(containsSpan("3", .number, source: source, result: result))
    #expect(containsSpan("5", .number, source: source, result: result))
    #expect(containsSpan("\"tsx\"", .string, source: source, result: result))
}

@Test(arguments: ["next.config.ts", "server.mts", "server.cts"])
func typescriptModuleFilesKeepTypedSyntax(path: String) async {
    let source = """
        import type { NextConfig } from "next";
        const config: NextConfig = { reactStrictMode: true };
        export default config;
        """
    let result = await frameworkHighlights(source, at: path)
    #expect(!result.isLimited)
    #expect(containsSpan("NextConfig", .type, source: source, result: result, options: .backwards))
    #expect(containsSpan("true", .keyword, source: source, result: result))
    #expect(containsSpan("export", .keyword, source: source, result: result))
}

private func frameworkHighlights(_ source: String, at path: String) async -> SyntaxHighlights {
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/fixture/" + path), version: 1, text: source)
    return await TreeSyntax().highlightsWithStatus(for: snapshot)
}

private func containsSpan(
    _ token: String, _ kind: SyntaxKind, source: String, result: SyntaxHighlights,
    options: NSString.CompareOptions = []
) -> Bool {
    let range = (source as NSString).range(of: token, options: options)
    return result.spans.contains { $0.kind == kind && $0.range == range }
}
