import Foundation
import LoffoDomain
import LoffoProcessing
import LoffoSyntax
import Testing

@testable import LoffoFeatures

@Test func outlineProjectionReportsTruncationAndUsesSourceIdentity() async throws {
    let cache = OutlineProjectionCache(admission: WorkAdmission(), extract: SyntaxOutline.extract)
    let prefix =
        "// func commentIsNotADeclaration() {}\nlet text = \"function stringIsNotADeclaration\"\n/*\nfunc blockCommentIsNotADeclaration() {}\n*/\nlet marker = \"😀\"\n"
    let declarations = (0..<258).map { "func item\($0)() {}\n" }.joined()
    let presentation = CodePresentation(
        text: prefix + declarations + String(repeating: "// tail\n", count: 100))

    async let first = cache.outline(for: presentation, path: "outline.swift")
    async let second = cache.outline(for: presentation, path: "outline.swift")
    let (firstResult, secondResult) = try await (first, second)

    #expect(firstResult == secondResult)
    #expect(firstResult.symbols.count == 256)
    #expect(firstResult.symbols.first?.name == "item0")
    #expect(firstResult.symbols.first?.line == 6)
    #expect(firstResult.symbols.last?.name == "item255")
    #expect(firstResult == .declarations(firstResult.symbols, isPartial: true))
    #expect(firstResult.symbols.map(\.id).count == Set(firstResult.symbols.map(\.id)).count)
    #expect(await cache.diagnosticBuildCount == 1)
}

@Test func outlineProjectionClearsStaleResultsOnMemoryPressure() async throws {
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: 1_024 * 1_024)
    let cache = OutlineProjectionCache(admission: admission, extract: SyntaxOutline.extract)
    let presentation = CodePresentation(text: (0..<2_000).map { "struct Item\($0) {}\n" }.joined())
    let admissionPermit = try await admission.acquire(bytes: 1)
    let pending = Task { try await cache.outline(for: presentation, path: "outline.swift") }
    for _ in 0..<200 where await admission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 1)

    await cache.discardAll()
    await admissionPermit.release()
    #expect(try await pending.value.symbols.count == 256)
    #expect(await cache.cachedEstimatedBytes == 0)

    _ = try await cache.outline(for: presentation, path: "outline.swift")
    #expect(await cache.diagnosticBuildCount == 2)
    #expect(await cache.diagnosticEntryCount == 1)
    #expect(await cache.cachedEstimatedBytes > 0)
    #expect(await cache.cachedEntryCount == 1)
}

@Test func outlineProjectionReturnsEmptyForFilesWithoutRecognizedDeclarations() async throws {
    let cache = OutlineProjectionCache(admission: WorkAdmission(), extract: SyntaxOutline.extract)
    let presentation = CodePresentation(text: "let value = 42\n// no declaration\n")
    #expect(
        try await cache.outline(for: presentation, path: "outline.swift")
            == .declarations([], isPartial: false))
}

@Test func closingOneOutlineSubscriberKeepsTheOtherAndLastCloseRemovesQueuedWork() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let cache = OutlineProjectionCache(admission: admission, extract: SyntaxOutline.extract)
    let document = CodePresentation(text: "struct Example {}")
    let admissionPermit = try await admission.acquire(bytes: 1)
    let requests = (0..<5).map { _ in Task { try await cache.outline(for: document, path: "file.swift") } }
    for _ in 0..<500 where await cache.diagnosticSubscriberCount < 5 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await cache.diagnosticSubscriberCount == 5)
    requests[0].cancel()
    for _ in 0..<500 where await cache.diagnosticSubscriberCount != 4 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await cache.diagnosticSubscriberCount == 4)
    #expect(await admission.queuedJobs == 1)
    for request in requests.dropFirst() { request.cancel() }
    for _ in 0..<500 where await admission.queuedJobs != 0 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 0)
    #expect(await cache.diagnosticSubscriberCount == 0)
    await admissionPermit.release()
    for request in requests {
        await #expect(throws: CancellationError.self) { try await request.value }
    }
    #expect(await cache.diagnosticEntryCount == 0)
    #expect(try await cache.outline(for: document, path: "file.swift").symbols.first?.name == "Example")
    #expect(await cache.diagnosticBuildCount == 2)
}

@Test func outlineUsesLanguageGrammarAndReportsUnsupportedFiles() async throws {
    let cache = OutlineProjectionCache(admission: WorkAdmission(), extract: SyntaxOutline.extract)
    for (path, text, names) in [
        ("code.py", "class Read:\n    def show(self): pass\n", ["Read", "show"]),
        ("code.rs", "struct Doc;\nfn read() {}\n", ["Doc", "read"]),
        ("code.swift", "actor Worker {}\r\nprotocol P { func value() }\r\n", ["Worker", "P", "value"]),
        ("code.ts", "interface Result {}\nfunction read() {}\n", ["Result", "read"]),
        ("code.go", "package main\nfunc main() {}\n", ["main"]),
    ] {
        let projection = try await cache.outline(for: CodePresentation(text: text), path: path)
        #expect(projection.symbols.map(\.name) == names)
        #expect(projection == .declarations(projection.symbols, isPartial: false))
    }
    let source = CodePresentation(text: "class Example: pass")
    #expect(try await cache.outline(for: source, path: "a.txt") == .unsupported)
    #expect(try await cache.outline(for: source, path: "a.py").symbols.first?.name == "Example")
}
