import Foundation
import LoffoDomain

public struct PreviewCacheGeneration: Equatable, Sendable {
    fileprivate let cacheEpoch: UInt64
    fileprivate let workspaceEpoch: UUID
}

/// App-owned LRU for immutable presentations shared by workspace windows.
/// The byte count is an estimate for cached values, not a cap on active UI or AppKit allocations.
@MainActor public final class PreviewCache {
    private struct Key: Hashable {
        let workspace: OpenedWorkspaceRoot
        let path: Data
        let comparison: Bool
        let comparisonRevision: String?
        let expanded: Bool
        let sideBySide: Bool
        let options: DiffOptions
    }
    private struct Entry {
        let presentation: CodePresentation
        let version: UInt64
        let refinement: UInt64
        let cost: Int
    }
    private struct ImageKey: Hashable {
        let workspace: OpenedWorkspaceRoot
        let path: Data
    }
    private struct ImageEntry {
        let preview: ImagePreview
        let cost: Int
    }
    private struct PDFEntry {
        let preview: PDFPreview
        let cost: Int
    }

    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var imageEntries: [ImageKey: ImageEntry] = [:]
    private var imageOrder: [ImageKey] = []
    private var pdfEntries: [ImageKey: PDFEntry] = [:]
    private var pdfOrder: [ImageKey] = []
    private var workspaceLeases: [OpenedWorkspaceRoot: Int] = [:]
    private var workspaceEpochs: [OpenedWorkspaceRoot: UUID] = [:]
    let fileHistories = WorkspaceRevisionCache<[FileCommit]>(maximumBytes: 1_024 * 1_024, maximumEntries: 32)
    let baselines = WorkspaceRevisionCache<BaselineSnapshot>(
        maximumBytes: 8 * 1_024 * 1_024, maximumEntries: 16)
    private var cacheEpoch: UInt64 = 0
    public private(set) var bytes = 0
    public private(set) var imageBytes = 0
    public private(set) var pdfBytes = 0
    public var cachedRevisionBytes: Int { fileHistories.cachedBytes + baselines.cachedBytes }
    public let maximumEntries: Int
    public let maximumBytes: Int

    public init(maximumEntries: Int = 32, maximumBytes: Int = 32 * 1_024 * 1_024) {
        self.maximumEntries = maximumEntries
        self.maximumBytes = maximumBytes
    }

    public func acquire(workspace: OpenedWorkspaceRoot) {
        let key = workspace
        workspaceLeases[key, default: 0] += 1
    }

    public func generation(for workspace: OpenedWorkspaceRoot) -> PreviewCacheGeneration? {
        let key = workspace
        guard workspaceLeases[key] != nil else { return nil }
        let workspaceEpoch = workspaceEpochs[key] ?? UUID()
        workspaceEpochs[key] = workspaceEpoch
        return PreviewCacheGeneration(cacheEpoch: cacheEpoch, workspaceEpoch: workspaceEpoch)
    }

    @discardableResult
    public func release(workspace: OpenedWorkspaceRoot) -> Bool {
        let key = workspace
        guard let leases = workspaceLeases[key] else { return false }
        if leases > 1 {
            workspaceLeases[key] = leases - 1
            return false
        }
        workspaceLeases.removeValue(forKey: key)
        workspaceEpochs.removeValue(forKey: key)
        fileHistories.remove(workspace: key)
        baselines.remove(workspace: key)
        removeEntries(where: { $0.workspace == key })
        removeImages(where: { $0.workspace == key })
        removePDFs(where: { $0.workspace == key })
        return true
    }

    public func value(
        workspace: OpenedWorkspaceRoot, path: String, comparison: Bool, comparisonRevision: String? = nil,
        expanded: Bool, sideBySide: Bool = false, options: DiffOptions = DiffOptions()
    ) -> CodePresentation? {
        let key = Key(
            workspace: workspace, path: Data(path.utf8),
            comparison: comparison, comparisonRevision: comparisonRevision, expanded: expanded,
            sideBySide: sideBySide, options: comparison ? options : DiffOptions())
        return entry(for: key)?.presentation
    }

    func refinedReading(
        workspace: OpenedWorkspaceRoot, path: String, snapshot: TextSnapshot
    ) -> CodePresentation? {
        let key = Key(
            workspace: workspace, path: Data(path.utf8), comparison: false, comparisonRevision: nil,
            expanded: false, sideBySide: false, options: DiffOptions())
        guard let entry = entry(for: key), entry.refinement > 0, entry.version == snapshot.version,
            entry.presentation.readingContentID == snapshot.content.id
        else { return nil }
        return entry.presentation
    }

    private func entry(for key: Key) -> Entry? {
        guard let entry = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry
    }

    public func imageValue(workspace: OpenedWorkspaceRoot, path: String) -> ImagePreview? {
        let key = ImageKey(workspace: workspace, path: Data(path.utf8))
        guard let entry = imageEntries[key] else { return nil }
        imageOrder.removeAll { $0 == key }
        imageOrder.append(key)
        return entry.preview
    }

    public func pdfValue(workspace: OpenedWorkspaceRoot, path: String) -> PDFPreview? {
        let key = ImageKey(workspace: workspace, path: Data(path.utf8))
        guard let entry = pdfEntries[key] else { return nil }
        pdfOrder.removeAll { $0 == key }
        pdfOrder.append(key)
        return entry.preview
    }

    public func insertImage(
        _ preview: ImagePreview, workspace: OpenedWorkspaceRoot, path: String,
        generation expectedGeneration: PreviewCacheGeneration
    ) {
        let workspaceKey = workspace
        guard isCurrent(expectedGeneration, workspace: workspaceKey) else { return }
        let key = ImageKey(workspace: workspaceKey, path: Data(path.utf8))
        let cost = preview.thumbnailData.count
        guard cost > 0, cost <= 8 * 1_024 * 1_024 else { return }
        if let previous = imageEntries.removeValue(forKey: key) { imageBytes -= previous.cost }
        imageOrder.removeAll { $0 == key }
        while !imageOrder.isEmpty
            && (imageOrder.count >= 8 || imageBytes + cost > 8 * 1_024 * 1_024)
        {
            let oldest = imageOrder.removeFirst()
            if let removed = imageEntries.removeValue(forKey: oldest) { imageBytes -= removed.cost }
        }
        imageEntries[key] = ImageEntry(preview: preview, cost: cost)
        imageOrder.append(key)
        imageBytes += cost
    }

    public func insertPDF(
        _ preview: PDFPreview, workspace: OpenedWorkspaceRoot, path: String,
        generation expectedGeneration: PreviewCacheGeneration
    ) {
        let workspaceKey = workspace
        guard isCurrent(expectedGeneration, workspace: workspaceKey) else { return }
        let key = ImageKey(workspace: workspaceKey, path: Data(path.utf8))
        let cost = preview.pages.reduce(0) { $0 + $1.thumbnailData.count }
        guard cost > 0, cost <= PDFPreviewLimits.maximumTotalThumbnailBytes else { return }
        if let previous = pdfEntries.removeValue(forKey: key) { pdfBytes -= previous.cost }
        pdfOrder.removeAll { $0 == key }
        while !pdfOrder.isEmpty
            && (pdfOrder.count >= 4 || pdfBytes + cost > PDFPreviewLimits.maximumTotalThumbnailBytes)
        {
            let oldest = pdfOrder.removeFirst()
            if let removed = pdfEntries.removeValue(forKey: oldest) { pdfBytes -= removed.cost }
        }
        pdfEntries[key] = PDFEntry(preview: preview, cost: cost)
        pdfOrder.append(key)
        pdfBytes += cost
    }

    public func insert(
        _ presentation: CodePresentation, workspace: OpenedWorkspaceRoot, path: String, comparison: Bool,
        comparisonRevision: String? = nil, expanded: Bool, sideBySide: Bool = false,
        options: DiffOptions = DiffOptions(),
        version: UInt64, refinement: UInt64 = 0,
        generation expectedGeneration: PreviewCacheGeneration
    ) {
        let workspaceKey = workspace
        guard isCurrent(expectedGeneration, workspace: workspaceKey) else { return }
        let key = Key(
            workspace: workspaceKey, path: Data(path.utf8),
            comparison: comparison, comparisonRevision: comparisonRevision, expanded: expanded,
            sideBySide: sideBySide, options: comparison ? options : DiffOptions())
        // A budget or timeout fallback is useful for first paint only. Let the next
        // reader retry, and never displace a successful refinement of the same snapshot.
        let refinement = !comparison && presentation.syntaxLimited ? 0 : refinement
        if let previous = entries[key],
            previous.version > version
                || (previous.version == version && previous.refinement > refinement
                    && previous.presentation.readingContentID == presentation.readingContentID)
        {
            return
        }
        let cost = presentation.estimatedCacheBytes
        guard cost > 0 else { return }
        if let old = entries.removeValue(forKey: key) { bytes -= old.cost }
        let otherLayout = Key(
            workspace: key.workspace, path: key.path, comparison: key.comparison,
            comparisonRevision: key.comparisonRevision,
            expanded: key.expanded, sideBySide: !key.sideBySide, options: key.options)
        if let old = entries.removeValue(forKey: otherLayout) {
            bytes -= old.cost
            order.removeAll { $0 == otherLayout }
        }
        order.removeAll { $0 == key }
        guard maximumEntries > 0, cost <= maximumBytes else { return }
        while !order.isEmpty && (order.count >= maximumEntries || bytes + cost > maximumBytes) {
            let oldest = order.removeFirst()
            if let old = entries.removeValue(forKey: oldest) { bytes -= old.cost }
        }
        entries[key] = Entry(presentation: presentation, version: version, refinement: refinement, cost: cost)
        order.append(key)
        bytes += cost
    }

    public func removeAll() {
        cacheEpoch &+= 1
        fileHistories.removeAll()
        baselines.removeAll()
        workspaceEpochs.removeAll()
        entries.removeAll()
        order.removeAll()
        bytes = 0
        imageEntries.removeAll()
        imageOrder.removeAll()
        imageBytes = 0
        pdfEntries.removeAll()
        pdfOrder.removeAll()
        pdfBytes = 0
    }

    public func remove(workspace: OpenedWorkspaceRoot, path: String, comparison: Bool) {
        let path = Data(path.utf8)
        workspaceEpochs[workspace] = UUID()
        removeEntries { $0.workspace == workspace && $0.path == path && $0.comparison == comparison }
        removeImages { $0.workspace == workspace && $0.path == path }
        removePDFs { $0.workspace == workspace && $0.path == path }
    }

    func invalidate(workspace: OpenedWorkspaceRoot) {
        fileHistories.remove(workspace: workspace)
        baselines.remove(workspace: workspace)
        workspaceEpochs[workspace] = UUID()
        removeEntries { $0.workspace == workspace }
        removeImages { $0.workspace == workspace }
        removePDFs { $0.workspace == workspace }
    }

    private func removeEntries(where predicate: (Key) -> Bool) {
        let removed = entries.keys.filter(predicate)
        for key in removed {
            if let entry = entries.removeValue(forKey: key) { bytes -= entry.cost }
        }
        order.removeAll(where: predicate)
    }

    private func removeImages(where predicate: (ImageKey) -> Bool) {
        let removed = imageEntries.keys.filter(predicate)
        for key in removed {
            if let entry = imageEntries.removeValue(forKey: key) { imageBytes -= entry.cost }
        }
        imageOrder.removeAll(where: predicate)
    }

    private func removePDFs(where predicate: (ImageKey) -> Bool) {
        for key in pdfEntries.keys.filter(predicate) {
            if let removed = pdfEntries.removeValue(forKey: key) { pdfBytes -= removed.cost }
        }
        pdfOrder.removeAll(where: predicate)
    }

    func isCurrent(_ generation: PreviewCacheGeneration, workspace: OpenedWorkspaceRoot) -> Bool {
        workspaceLeases[workspace] != nil
            && generation.cacheEpoch == cacheEpoch
            && generation.workspaceEpoch == workspaceEpochs[workspace]
    }

}
