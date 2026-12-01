import Foundation
import LoffoDomain
import Testing

@testable import LoffoFeatures

@Test @MainActor func pdfPreviewCacheIsBudgetedAndReleasedWithWorkspaceLease() throws {
    let cache = PreviewCache()
    let workspace = URL(fileURLWithPath: "/project-pdf")
    cache.acquire(workspace: workspace)
    let generation = try #require(cache.generation(for: workspace))
    let page = PDFPagePreview(
        pageNumber: 1, thumbnailData: Data(repeating: 1, count: 64),
        pixelWidth: 100, pixelHeight: 140)
    let preview = PDFPreview(pages: [page], pageCount: 1)

    cache.insertPDF(preview, workspace: workspace, path: "manual.pdf", generation: generation)
    #expect(cache.pdfBytes == 64)
    #expect(cache.pdfValue(workspace: workspace, path: "manual.pdf") == preview)

    cache.release(workspace: workspace)
    #expect(cache.pdfValue(workspace: workspace, path: "manual.pdf") == nil)
    #expect(cache.pdfBytes == 0)
}

@Test @MainActor func previewCacheSeparatesModesAndEvictsWithinTheAppBudget() throws {
    let cache = PreviewCache(maximumEntries: 2, maximumBytes: 128)
    let firstWorkspace = URL(fileURLWithPath: "/project-one")
    let secondWorkspace = URL(fileURLWithPath: "/project-two")
    cache.acquire(workspace: firstWorkspace)
    cache.acquire(workspace: firstWorkspace)
    cache.acquire(workspace: secondWorkspace)
    let firstGeneration = try #require(cache.generation(for: firstWorkspace))
    cache.insert(
        CodePresentation(text: "one", estimatedCacheBytes: 20), workspace: firstWorkspace, path: "a",
        comparison: false, expanded: false, version: 1, generation: firstGeneration)
    cache.insert(
        CodePresentation(text: "two", estimatedCacheBytes: 20), workspace: firstWorkspace, path: "b",
        comparison: false, expanded: false, version: 1, generation: firstGeneration)
    #expect(
        cache.value(workspace: firstWorkspace, path: "a", comparison: true, expanded: false) == nil)
    #expect(
        cache.value(workspace: firstWorkspace, path: "a", comparison: false, expanded: false)?.text == "one")
    #expect(cache.value(workspace: secondWorkspace, path: "a", comparison: false, expanded: false) == nil)
    cache.insert(
        CodePresentation(text: "new", estimatedCacheBytes: 20), workspace: firstWorkspace, path: "c",
        comparison: false, expanded: false, version: 2, generation: firstGeneration)
    #expect(cache.value(workspace: firstWorkspace, path: "b", comparison: false, expanded: false) == nil)
    cache.insert(
        CodePresentation(text: "old", estimatedCacheBytes: 20), workspace: firstWorkspace, path: "c",
        comparison: false, expanded: false, version: 1, generation: firstGeneration)
    #expect(
        cache.value(workspace: firstWorkspace, path: "c", comparison: false, expanded: false)?.text == "new")
    cache.insert(
        CodePresentation(text: String(repeating: "x", count: 33), estimatedCacheBytes: 132),
        workspace: firstWorkspace,
        path: "large", comparison: false, expanded: false, version: 1, generation: firstGeneration)
    #expect(
        cache.value(workspace: firstWorkspace, path: "large", comparison: false, expanded: false) == nil)
    #expect(cache.bytes <= 128)
    cache.release(workspace: firstWorkspace)
    #expect(
        cache.value(workspace: firstWorkspace, path: "c", comparison: false, expanded: false)?.text == "new")
    cache.release(workspace: firstWorkspace)
    #expect(
        cache.value(workspace: firstWorkspace, path: "c", comparison: false, expanded: false) == nil)
    #expect(cache.bytes == 0)
    cache.release(workspace: secondWorkspace)
    cache.removeAll()
    #expect(cache.bytes == 0)
}

@Test @MainActor func invalidatedCacheRejectsAnOlderWindowsInFlightResult() throws {
    let cache = PreviewCache()
    let workspace = URL(fileURLWithPath: "/project")
    cache.acquire(workspace: workspace)
    let oldGeneration = try #require(cache.generation(for: workspace))
    cache.remove(workspace: workspace, path: "file", comparison: true)
    cache.insert(
        CodePresentation(text: "obsolete", estimatedCacheBytes: 40), workspace: workspace, path: "file",
        comparison: true,
        expanded: false, version: 1, generation: oldGeneration)
    #expect(cache.value(workspace: workspace, path: "file", comparison: true, expanded: false) == nil)
    cache.insert(
        CodePresentation(text: "current", estimatedCacheBytes: 40), workspace: workspace, path: "file",
        comparison: true,
        expanded: false, version: 2, generation: try #require(cache.generation(for: workspace)))
    #expect(
        cache.value(workspace: workspace, path: "file", comparison: true, expanded: false)?.text == "current")
}

@Test @MainActor func previewCacheUsesProjectionEstimateAndReplacesTheOtherLayout() throws {
    let cache = PreviewCache(maximumEntries: 8, maximumBytes: 128)
    let workspace = URL(fileURLWithPath: "/project")
    cache.acquire(workspace: workspace)
    let generation = try #require(cache.generation(for: workspace))
    cache.insert(
        CodePresentation(text: "unified", estimatedCacheBytes: 90), workspace: workspace,
        path: "file.swift", comparison: true, expanded: false, version: 1, generation: generation)
    #expect(cache.bytes == 90)

    cache.insert(
        CodePresentation(text: "side", estimatedCacheBytes: 110), workspace: workspace,
        path: "file.swift", comparison: true, expanded: false, sideBySide: true, version: 1,
        generation: generation)
    #expect(cache.bytes == 110)
    #expect(
        cache.value(workspace: workspace, path: "file.swift", comparison: true, expanded: false)
            == nil)
    #expect(
        cache.value(
            workspace: workspace, path: "file.swift", comparison: true, expanded: false,
            sideBySide: true)?.text == "side")

    cache.insert(
        CodePresentation(text: "other", estimatedCacheBytes: 80), workspace: workspace,
        path: "other.swift", comparison: true, expanded: false, version: 1, generation: generation)
    #expect(cache.bytes == 80)
    #expect(
        cache.value(
            workspace: workspace, path: "file.swift", comparison: true, expanded: false,
            sideBySide: true) == nil)
}

@Test func projectionCacheCostsIncludeTheSideBySideRepresentation() throws {
    let result = DiffResult(
        lines: [
            DiffLine(text: "old value\n", kind: .removed, oldNumber: 1, newNumber: nil),
            DiffLine(text: "new value\n", kind: .added, oldNumber: nil, newNumber: 1),
        ], isCoarse: false)
    let unified = UnifiedProjection(result: result)
    let sideBySide = try SideBySideProjection.cancellable(result: result)
    #expect(unified.estimatedCacheBytes > 0)
    #expect(sideBySide.estimatedAdditionalCacheBytes > 0)
    #expect(
        unified.estimatedCacheBytes + sideBySide.estimatedAdditionalCacheBytes > unified.estimatedCacheBytes)
}

@Test @MainActor func invalidatingWorkspacePreviewsKeepsOtherWorkspaceAndRejectsOldResults() throws {
    let cache = PreviewCache()
    let replacedWorkspace = URL(fileURLWithPath: "/replaced-project")
    let otherWorkspace = URL(fileURLWithPath: "/other-project")
    cache.acquire(workspace: replacedWorkspace)
    cache.acquire(workspace: otherWorkspace)
    let oldGeneration = try #require(cache.generation(for: replacedWorkspace))
    let otherGeneration = try #require(cache.generation(for: otherWorkspace))
    cache.insert(
        CodePresentation(text: "obsolete", estimatedCacheBytes: 40), workspace: replacedWorkspace,
        path: "file",
        comparison: false, expanded: false, version: 1, generation: oldGeneration)
    cache.insert(
        CodePresentation(text: "keep", estimatedCacheBytes: 40), workspace: otherWorkspace, path: "file",
        comparison: false, expanded: false, version: 1, generation: otherGeneration)

    cache.invalidate(workspace: replacedWorkspace)
    cache.insert(
        CodePresentation(text: "late obsolete", estimatedCacheBytes: 40), workspace: replacedWorkspace,
        path: "late",
        comparison: false, expanded: false, version: 2, generation: oldGeneration)
    cache.insert(
        CodePresentation(text: "current", estimatedCacheBytes: 40), workspace: replacedWorkspace,
        path: "current", comparison: false, expanded: false, version: 2,
        generation: try #require(cache.generation(for: replacedWorkspace)))

    #expect(
        cache.value(workspace: replacedWorkspace, path: "file", comparison: false, expanded: false)
            == nil)
    #expect(
        cache.value(workspace: replacedWorkspace, path: "late", comparison: false, expanded: false)
            == nil)
    #expect(
        cache.value(
            workspace: replacedWorkspace, path: "current", comparison: false, expanded: false
        )?.text == "current")
    #expect(
        cache.value(workspace: otherWorkspace, path: "file", comparison: false, expanded: false)?.text
            == "keep")
}

@Test @MainActor func discardingPreviewsKeepsActiveValueAndRejectsOlderResults() throws {
    let cache = PreviewCache()
    let workspace = URL(fileURLWithPath: "/project")
    cache.acquire(workspace: workspace)
    let generation = try #require(cache.generation(for: workspace))
    cache.insert(
        CodePresentation(text: "visible", estimatedCacheBytes: 40), workspace: workspace, path: "file",
        comparison: false,
        expanded: false, version: 1, generation: generation)
    let active = cache.value(workspace: workspace, path: "file", comparison: false, expanded: false)
    cache.removeAll()
    cache.insert(
        CodePresentation(text: "obsolete", estimatedCacheBytes: 40), workspace: workspace, path: "file",
        comparison: false,
        expanded: false, version: 1, generation: generation)
    #expect(active?.text == "visible")
    #expect(cache.bytes == 0)
    #expect(cache.value(workspace: workspace, path: "file", comparison: false, expanded: false) == nil)
}

@Test @MainActor func imagePreviewsShareWorkspaceLeasesAndStayWithinTheirOwnByteBudget() throws {
    let cache = PreviewCache(maximumEntries: 8, maximumBytes: 1_024)
    let first = URL(fileURLWithPath: "/image-project")
    let second = URL(fileURLWithPath: "/other-project")
    cache.acquire(workspace: first)
    cache.acquire(workspace: first)
    cache.acquire(workspace: second)
    let preview = ImagePreview(thumbnailData: Data(repeating: 1, count: 32), pixelWidth: 4, pixelHeight: 4)
    let firstGeneration = try #require(cache.generation(for: first))

    cache.insertImage(preview, workspace: first, path: "icon.png", generation: firstGeneration)
    #expect(cache.imageValue(workspace: first, path: "icon.png") == preview)
    #expect(cache.imageBytes == 32)

    cache.release(workspace: first)
    #expect(cache.imageValue(workspace: first, path: "icon.png") == preview)
    cache.release(workspace: first)
    #expect(cache.imageValue(workspace: first, path: "icon.png") == nil)
    #expect(cache.imageBytes == 0)

    let secondGeneration = try #require(cache.generation(for: second))
    cache.insertImage(
        ImagePreview(
            thumbnailData: Data(repeating: 2, count: 8 * 1_024 * 1_024 + 1),
            pixelWidth: 4, pixelHeight: 4),
        workspace: second, path: "large.png", generation: secondGeneration)
    #expect(cache.imageValue(workspace: second, path: "large.png") == nil)
    #expect(cache.imageBytes == 0)

    cache.release(workspace: second)
}

@Test @MainActor func releasedWorkspaceRejectsLatePresentationAndImageResults() throws {
    let cache = PreviewCache()
    let workspace = URL(fileURLWithPath: "/closing-project")
    cache.acquire(workspace: workspace)
    let inFlightGeneration = try #require(cache.generation(for: workspace))
    cache.insert(
        CodePresentation(text: "visible", estimatedCacheBytes: 40), workspace: workspace,
        path: "current.swift", comparison: false, expanded: false, version: 1,
        generation: inFlightGeneration)
    cache.release(workspace: workspace)

    cache.insert(
        CodePresentation(text: "late", estimatedCacheBytes: 40), workspace: workspace,
        path: "late.swift", comparison: false, expanded: false, version: 2,
        generation: inFlightGeneration)
    cache.insertImage(
        ImagePreview(thumbnailData: Data(repeating: 1, count: 32), pixelWidth: 4, pixelHeight: 4),
        workspace: workspace, path: "late.png", generation: inFlightGeneration)

    #expect(
        cache.value(workspace: workspace, path: "current.swift", comparison: false, expanded: false) == nil)
    #expect(cache.value(workspace: workspace, path: "late.swift", comparison: false, expanded: false) == nil)
    #expect(cache.imageValue(workspace: workspace, path: "late.png") == nil)
    #expect(cache.bytes == 0)
    #expect(cache.imageBytes == 0)
    #expect(cache.generation(for: workspace) == nil)
}
