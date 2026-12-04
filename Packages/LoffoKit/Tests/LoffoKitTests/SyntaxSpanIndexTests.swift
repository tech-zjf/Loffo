import Foundation
import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoEditorUI

@Test func editorContentIndexCacheSharesOneBuildAcrossWindows() async throws {
    let admission = WorkAdmission(maximumJobs: 2, maximumBytes: 2 * 1_024 * 1_024)
    let cache = EditorContentIndexCache(admission: admission)
    let id = UUID()
    let text = (0..<5_000).map { "let value\($0) = \($0)\n" }.joined()
    let syntax = [SyntaxSpan(range: NSRange(location: 0, length: 3), kind: .keyword)]
    let presentation = CodePresentation(text: text, syntax: syntax, id: id)

    async let first = cache.index(for: presentation, estimatedBytes: 1_024 * 1_024)
    async let second = cache.index(for: presentation, estimatedBytes: 1_024 * 1_024)
    let (firstIndex, secondIndex) = try await (first, second)

    #expect(firstIndex.lineStarts == secondIndex.lineStarts)
    #expect(firstIndex.lineStarts.count == 5_001)
    #expect(firstIndex.estimatedBytes == secondIndex.estimatedBytes)
    #expect(await cache.diagnosticBuildCount == 1)
    #expect(await cache.cachedEstimatedBytes == firstIndex.estimatedBytes)
    #expect(await admission.activeJobs == 0)
}

@Test func reopenedReadingWindowsReuseOnlyIdenticalTextAndHighlightInputs() async throws {
    let cache = EditorContentIndexCache(admission: WorkAdmission())
    let url = URL(fileURLWithPath: "/project/reader.swift")
    let text = TextSnapshot(url: url, version: 1, text: "let\nx")
    let range = NSRange(location: 0, length: 3)
    let highlights = SyntaxHighlights(spans: [.init(range: range, kind: .keyword)], isLimited: false)
    let first = CodePresentation(reading: text, highlights: highlights)
    let reopened = CodePresentation(reading: text, highlights: highlights)
    #expect(first.id != reopened.id)
    _ = try await cache.index(for: first, estimatedBytes: 1024)
    let shared = try await cache.index(for: reopened, estimatedBytes: 1024)
    #expect(shared.lineStarts == [0, 4])
    #expect(await cache.diagnosticBuildCount == 1)

    let limited = SyntaxHighlights(spans: [.init(range: range, kind: .comment)], isLimited: true)
    let changedSyntax = CodePresentation(reading: text, highlights: limited)
    let different = try await cache.index(for: changedSyntax, estimatedBytes: 1024)
    #expect(changedSyntax.syntaxLimited)
    #expect(different.syntax.intersecting(range, storageLength: 5).map(\.kind) == [.comment])
    let edited = TextSnapshot(url: url, version: 2, text: "long first\nx")
    let differentText = CodePresentation(reading: edited, highlights: highlights)
    let other = try await cache.index(for: differentText, estimatedBytes: 1024)
    #expect(other.lineStarts == [0, 11])
    #expect(await cache.diagnosticBuildCount == 3)
}

@Test func editorContentIndexCacheSeparatesDiffSidesAndBoundsEntries() async throws {
    let cache = EditorContentIndexCache(
        admission: WorkAdmission(), maximumBytes: 1_024 * 1_024, maximumEntries: 1)
    let id = UUID()
    let presentation = CodePresentation(text: "before\nafter\n", id: id)

    _ = try await cache.index(
        for: presentation, side: .before,
        estimatedBytes: 64 * 1_024)
    _ = try await cache.index(
        for: presentation, side: .after,
        estimatedBytes: 64 * 1_024)

    #expect(await cache.diagnosticBuildCount == 2)
    #expect(await cache.cachedEstimatedBytes <= 1_024 * 1_024)
}

@Test func editorContentIndexCacheDoesNotRepopulateAfterMemoryPressure() async throws {
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: 1_024 * 1_024)
    let cache = EditorContentIndexCache(admission: admission)
    let id = UUID()
    let presentation = CodePresentation(text: (0..<2_000).map { "line \($0)\n" }.joined(), id: id)
    let admissionPermit = try await admission.acquire(bytes: 1)
    let pending = Task {
        try await cache.index(for: presentation, estimatedBytes: 64 * 1_024)
    }
    for _ in 0..<200 where await admission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await admission.queuedJobs == 1)

    await cache.discardAll()
    await admissionPermit.release()
    _ = try await pending.value
    #expect(await cache.cachedEstimatedBytes == 0)
    #expect(await cache.cachedEntryCount == 0)

    _ = try await cache.index(for: presentation, estimatedBytes: 64 * 1_024)
    #expect(await cache.diagnosticBuildCount == 2)
    #expect(await cache.cachedEstimatedBytes > 0)
}

@Test func syntaxIndexFindsOverlappingSpansInOriginalPaintOrder() {
    let spans = [
        SyntaxSpan(range: NSRange(location: 20, length: 6), kind: .string),
        SyntaxSpan(range: NSRange(location: 0, length: 40), kind: .comment),
        SyntaxSpan(range: NSRange(location: 22, length: 2), kind: .keyword),
        SyntaxSpan(range: NSRange(location: 100, length: 5), kind: .number),
        SyntaxSpan(range: NSRange(location: 23, length: 300), kind: .type),
    ]
    let found = SyntaxSpanIndex(spans).intersecting(NSRange(location: 23, length: 1), storageLength: 200)
    #expect(found.map(\.kind) == [.string, .comment, .keyword])
    #expect(SyntaxSpanIndex(spans).intersecting(NSRange(location: 40, length: 1), storageLength: 200).isEmpty)
}

@Test func syntaxIndexMatchesLinearReferenceAcrossLargeFile() {
    let spans = (0..<30_000).map {
        SyntaxSpan(range: NSRange(location: $0 * 8, length: 5), kind: .keyword)
    }
    let index = SyntaxSpanIndex(spans)
    for location in stride(from: 0, through: 240_000, by: 3_997) {
        let visible = NSRange(location: location, length: 151)
        let expected = spans.filter { NSIntersectionRange($0.range, visible).length > 0 }
        #expect(index.intersecting(visible, storageLength: 240_000).map(\.range) == expected.map(\.range))
    }
}

@Test func largeUnorderedSyntaxIndexPreservesPaintOrderAcrossTiesAndSparseOffsets() throws {
    let base = 1 << 42
    var spans = (0..<12_000).map { index in
        let location = base + (index * 131 % 127) * 1_024
        return SyntaxSpan(
            range: NSRange(location: location, length: 10 + index % 23),
            kind: index.isMultiple(of: 3) ? .comment : .keyword)
    }
    spans.append(SyntaxSpan(range: NSRange(location: Int.max - 1, length: 10), kind: .comment))
    spans.append(SyntaxSpan(range: NSRange(location: NSNotFound, length: 1), kind: .string))
    let index = try SyntaxSpanIndex.cancellable(spans)
    for bucket in stride(from: 0, through: 126, by: 7) {
        let start = base + bucket * 1_024
        let found = index.intersecting(NSRange(location: start, length: 1), storageLength: Int.max)
        let reference = spans.filter { $0.range.location == start }
        #expect(found.map(\.range) == reference.map(\.range))
        #expect(found.map(\.kind) == reference.map(\.kind))
    }
}

@Test func readingRefinementsShareValidatedLineStorageAndIndependentSnapshotsRemainDistinct() async throws {
    let content = try TextLimits.decodeIndexed(Data(String(repeating: "👨‍👦 e\u{301}\r\n", count: 20_000).utf8))
    let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/fixture.txt"), version: 1, content: content)
    let plain = CodePresentation(reading: snapshot)
    let refined = CodePresentation(
        reading: snapshot,
        highlights: SyntaxHighlights(
            spans: [.init(range: NSRange(location: 0, length: 2), kind: .string)], isLimited: false))
    let cache = EditorContentIndexCache(admission: WorkAdmission())
    let decoded = try #require(content.lineStarts)
    #expect(decoded.count == 20_001)
    #expect(plain.id != refined.id && plain.readingContentID == refined.readingContentID)
    #expect(plain.readingUTF16Length == snapshot.text.utf16.count)
    for presentation in [plain, refined] {
        let index = try await cache.index(
            for: presentation,
            estimatedBytes: presentation.estimatedCacheBytes)
        let sameStorage = decoded.withUnsafeBufferPointer { original in
            index.lineStarts.withUnsafeBufferPointer { $0.baseAddress == original.baseAddress }
        }
        #expect(sameStorage)
    }
    let other = TextSnapshot(url: snapshot.url, version: 1, text: "other text")
    #expect(CodePresentation(reading: other).readingContentID != refined.readingContentID)
    #expect(CodePresentation(text: snapshot.text).readingContentID == nil)
}

@Test func verifiedPlainReadingDoesNotQueueAnIndexBuild() async throws {
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: 1)
    let cache = EditorContentIndexCache(admission: admission)
    let content = try TextLimits.decodeIndexed(Data("😀\r\n中".utf8))
    let presentation = CodePresentation(
        reading: TextSnapshot(
            url: URL(fileURLWithPath: "/fixture.txt"), version: 1, content: content))

    let index = try await cache.index(
        for: presentation, estimatedBytes: 1_024)

    #expect(index.lineStarts == [0, 4])
    #expect(presentation.readingUTF16Length == 5)
    #expect(await cache.diagnosticBuildCount == 0)
}
