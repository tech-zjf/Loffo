import Foundation
import LoffoDomain
import Testing

@testable import LoffoFeatures

@Test func outlineProjectionStopsAfterFortyAndUsesSourceIdentity() async throws {
    let cache = OutlineProjectionCache(admission: WorkAdmission())
    let prefix =
        "// func commentIsNotADeclaration() {}\nlet text = \"function stringIsNotADeclaration\"\n/*\nfunc blockCommentIsNotADeclaration() {}\n*/\nlet marker = \"😀\"\n"
    let declarations = (0..<42).map { "func item\($0)() {}\n" }.joined()
    let presentation = CodePresentation(
        text: prefix + declarations + String(repeating: "tail\n", count: 10_000))

    async let first = cache.symbols(for: presentation)
    async let second = cache.symbols(for: presentation)
    let (firstResult, secondResult) = try await (first, second)

    #expect(firstResult == secondResult)
    #expect(firstResult.count == 40)
    #expect(firstResult.first?.name == "item0")
    #expect(firstResult.first?.line == 6)
    #expect(firstResult.last?.name == "item39")
    #expect(
        firstResult.first?.sourceRange.location
            == (presentation.text as NSString).range(of: "func item0").location)
    #expect(firstResult.map(\.id).count == Set(firstResult.map(\.id)).count)
    #expect(await cache.diagnosticBuildCount == 1)
}

@Test func outlineProjectionClearsStaleResultsOnMemoryPressure() async throws {
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: 1_024 * 1_024)
    let cache = OutlineProjectionCache(admission: admission)
    let presentation = CodePresentation(text: (0..<2_000).map { "struct Item\($0) {}\n" }.joined())
    try await admission.acquire(bytes: 1)
    let pending = Task { try await cache.symbols(for: presentation) }
    for _ in 0..<200 where await admission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 1)

    await cache.discardAll()
    await admission.release(bytes: 1)
    #expect(try await pending.value.count == 40)
    #expect(await cache.diagnosticCachedBytes == 0)

    _ = try await cache.symbols(for: presentation)
    #expect(await cache.diagnosticBuildCount == 2)
    #expect(await cache.diagnosticEntryCount == 1)
}

@Test func outlineProjectionReturnsEmptyForFilesWithoutRecognizedDeclarations() async throws {
    let cache = OutlineProjectionCache(admission: WorkAdmission())
    let presentation = CodePresentation(text: "let value = 42\n// no declaration\n")
    #expect(try await cache.symbols(for: presentation).isEmpty)
}

@Test func closingOneOutlineSubscriberKeepsTheOtherAndLastCloseRemovesQueuedWork() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let cache = OutlineProjectionCache(admission: admission)
    let document = CodePresentation(text: "struct Example {}")
    try await admission.acquire(bytes: 1)
    let requests = (0..<5).map { _ in Task { try await cache.symbols(for: document) } }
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
    await admission.release(bytes: 1)
    for request in requests {
        await #expect(throws: CancellationError.self) { try await request.value }
    }
    #expect(await cache.diagnosticEntryCount == 0)
    #expect(try await cache.symbols(for: document).first?.name == "Example")
    #expect(await cache.diagnosticBuildCount == 2)
}
