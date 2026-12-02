import Foundation
import LoffoDomain
import LoffoSyntax
import Testing

@Test func vueHighlightsTemplateDirectivesAndEmbeddedStylesAndScripts() async {
    let source = """
        <template>
          <Dashboard v-if="total > 42" :[buildKey(17)]="title" @click.stop="emit('active')">
            汉😀 {{ format(23) }}
          </Dashboard>
        </template>
        <script setup lang=ts>
        const caption: string = "revenue";
        </script>
        <script>
        export default { visible: true }
        </script>
        <style scoped>
        .dashboard { margin: 27px; }
        </style>
        <style lang="scss">
        $primary: 31px;
        .dashboard { padding: $primary; }
        </style>
        <style lang='less'>
        @secondary: 37px;
        .dashboard { padding: @secondary; }
        </style>
        """
    let result = await highlights(source)
    #expect(!result.isLimited)
    #expect(hasSpan("Dashboard", .type, in: source, result: result))
    #expect(hasSpan("v-if", .keyword, in: source, result: result))
    #expect(hasSpan("42", .number, in: source, result: result))
    #expect(hasSpan("17", .number, in: source, result: result))
    #expect(hasSpan("emit", .functionCall, in: source, result: result))
    #expect(hasSpan("23", .number, in: source, result: result))
    #expect(hasSpan("const", .keyword, in: source, result: result))
    #expect(hasSpan("string", .type, in: source, result: result))
    #expect(hasSpan("true", .keyword, in: source, result: result))
    #expect(hasNumericSpan(in: "27px", source: source, result: result))
    #expect(hasSpan("$primary", .property, in: source, result: result))
    #expect(hasNumericSpan(in: "31px", source: source, result: result))
    #expect(hasSpan("@secondary", .property, in: source, result: result))
    #expect(hasNumericSpan(in: "37px", source: source, result: result))
}

@Test func vueLeavesUnsupportedBlocksPlainAndColorsTheOtherBlocks() async {
    let source = """
        <template lang="pug">
          {{ 11 }}
        </template>
        <script lang="coffee">
        answer = 29
        </script>
        <style lang="sass">
        .layout
          padding: 19px
        </style>
        <script setup lang="ts">
        const result = 41
        </script>
        """
    let result = await highlights(source)
    #expect(result.isLimited)
    #expect(!hasSpan("11", .number, in: source, result: result))
    #expect(!hasSpan("29", .number, in: source, result: result))
    #expect(!hasNumericSpan(in: "19px", source: source, result: result))
    #expect(hasSpan("41", .number, in: source, result: result))
}

@Test func manyVueTemplateExpressionsKeepPrimaryScriptHighlightedAndReportLimit() async {
    let source = """
        <template>
        \(String(repeating: "<div>{{ count(13) }}</div>\n", count: 300))
        </template>
        <script setup>
        const important = 59
        </script>
        """
    let result = await highlights(source)
    #expect(result.isLimited)
    #expect(hasSpan("13", .number, in: source, result: result))
    #expect(hasSpan("59", .number, in: source, result: result))
}

@Test func vueIncrementalEditsAndLaterStandaloneSyntaxUseIndependentRanges() async {
    let syntax = TreeSyntax()
    let url = URL(fileURLWithPath: "/editable.vue")
    let initial = "<template><p>{{ count(10) }}</p></template><script>const count = 52</script>"
    let edited = "<template><p>汉😀 {{ count(19) }}</p></template><script>const count = 58</script>"
    let before = await syntax.highlightsWithStatus(for: .init(url: url, version: 1, text: initial))
    let after = await syntax.highlightsWithStatus(for: .init(url: url, version: 2, text: edited))
    #expect(!before.isLimited)
    #expect(!after.isLimited)
    #expect(hasSpan("10", .number, in: initial, result: before))
    #expect(hasSpan("19", .number, in: edited, result: after))
    #expect(hasSpan("58", .number, in: edited, result: after))

    let standalone = "const atStart = 27;"
    let result = await syntax.highlightsWithStatus(
        for: .init(url: URL(fileURLWithPath: "/standalone.ts"), version: 3, text: standalone))
    #expect(!result.isLimited)
    #expect(hasSpan("const", .keyword, in: standalone, result: result))
    #expect(hasSpan("27", .number, in: standalone, result: result))
}

private func highlights(_ source: String) async -> SyntaxHighlights {
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/dashboard.vue"), version: 1, text: source)
    return await TreeSyntax().highlightsWithStatus(for: snapshot)
}

private func hasSpan(
    _ token: String, _ kind: SyntaxKind, in source: String, result: SyntaxHighlights
) -> Bool {
    let range = (source as NSString).range(of: token)
    return result.spans.contains { $0.kind == kind && $0.range == range }
}

private func hasNumericSpan(in value: String, source: String, result: SyntaxHighlights) -> Bool {
    let range = (source as NSString).range(of: value)
    return result.spans.contains { span in
        span.kind == .number && span.range.location == range.location && span.range.length <= range.length
    }
}
