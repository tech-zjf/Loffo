import Combine
import Foundation
import LoffoDomain
import LoffoProcessing

/// Window-owned selection and snapshots. The workspace's listing queue coalesces filesystem invalidations.
@MainActor final class StagingSession: ObservableObject {
    let reader: (any WorkspaceStagingReading)?
    private let diff: any DiffComputing
    private let admission: WorkAdmission
    private(set) var opened: OpenedWorkspaceRoot?
    private var snapshot: StagingSnapshot?
    private var listing: Task<Void, Never>?
    private var comparison: Task<Void, Never>?
    private var generation = UUID()
    private var splitWorker: Task<Void, Never>?
    private var wantsSplit = false
    private(set) var diffOptions = DiffOptions()
    @Published private(set) var splitError: String?
    @Published private(set) var cursor = 0
    @Published private(set) var navigation: CodeNavigation?
    private var intent = UUID()
    private var dirty = false
    private var visible = true
    private var staleSnapshotRetries = 0
    private static let staleSnapshotRetryLimit = 2
    @Published private(set) var rows = StagingRows()
    @Published private(set) var selection: StagingRow.ID?
    @Published private(set) var presentation: CodePresentation?
    @Published private(set) var error: String?
    @Published private(set) var loading = false
    @Published private(set) var active = false
    private var requestedScope: StagingScope?
    private var preferredPath: String?
    private(set) var preferredGroup: StagingGroup?

    init(reader: (any WorkspaceStagingReading)?, diff: any DiffComputing, admission: WorkAdmission) {
        self.reader = reader
        self.diff = diff
        self.admission = admission
    }

    func open(
        _ root: OpenedWorkspaceRoot, preferredPath: String? = nil,
        preferredGroup: StagingGroup
    ) {
        guard reader != nil else { return }
        close()
        self.preferredPath = preferredPath
        requestedScope = preferredGroup.scope
        self.preferredGroup = preferredGroup
        opened = root
        active = true
        invalidate()
        refresh(explicit: true)
    }

    func close() {
        generation = UUID()
        intent = UUID()
        listing?.cancel()
        listing = nil
        splitWorker?.cancel()
        splitWorker = nil
        comparison?.cancel()
        comparison = nil
        snapshot = nil
        opened = nil
        preferredPath = nil
        preferredGroup = nil
        requestedScope = nil
        dirty = false
        staleSnapshotRetries = 0
        splitError = nil
        cursor = 0
        navigation = nil
        if active {
            active = false
            rows = StagingRows()
            selection = nil
            presentation = nil
            loading = false
            error = nil
        }
    }

    func setVisible(_ value: Bool) {
        visible = value
        if value { refresh() } else if active { invalidate() }
    }

    func invalidate() {
        guard active else { return }
        generation = UUID()
        dirty = true
        splitError = nil
        intent = UUID()
        splitWorker?.cancel()
        comparison?.cancel()
        snapshot = nil
        presentation = nil
        error = nil
        loading = true
    }

    func refresh(explicit: Bool = false) {
        guard visible || explicit, dirty, listing == nil, let reader, let opened else { return }
        dirty = false
        let version = generation
        listing = Task {
            defer {
                if !Task.isCancelled {
                    listing = nil
                    refresh()
                }
            }
            do {
                let current = try await reader.stagingSnapshot(in: opened)
                guard version == generation else { return }
                let previousSearch = rows.searchableFiles
                let projected = try await admission.run(
                    memory: .estimate(max(65_536, current.listing.records.count * 2048))
                ) { try StagingRows(current, previousSearch: previousSearch) }
                guard version == generation else { return }
                snapshot = current
                rows = projected
                applySelection()
            } catch {
                guard version == generation else { return }
                if Self.isStaleSnapshot(error) {
                    retryStaleSnapshot()
                    return
                }
                rows = StagingRows()
                selection = nil
                self.error = error.localizedDescription
                loading = false
            }
        }
    }

    /// An explicit request for a record on the opposite side follows that file across section moves.
    /// Picking another record on the requested side leaves the scope in force.
    func select(_ id: StagingRow.ID) {
        guard active, rows.byID[id] != nil else { return }
        if id.group.scope != requestedScope { requestedScope = nil }
        preferredPath = nil
        show(id)
    }

    /// Sidebar, drag and Quick Open resolve a path against the same two comparison scopes.
    func rowForOpening(path: Data) -> StagingRow.ID? {
        rows.preferredRow(path: path, group: preferredGroup)
    }

    func selectFile(_ id: StagingRow.ID) {
        guard active, rows.byID[id] != nil else { return }
        requestedScope = id.group.scope
        preferredPath = nil
        show(id)
    }

    /// Independent tabs are not subscribed to this session's listing. An observer may
    /// invalidate the generation during either Git read, just as it can for the main pane.
    func comparisonForTab(_ id: StagingRow.ID, in root: OpenedWorkspaceRoot) async throws -> ComparisonInput {
        guard let reader else { throw WorkspaceFailure.gitUnavailable }
        var retries = 0
        while true {
            try Task.checkCancellation()
            let current: StagingSnapshot
            do {
                current = try await reader.stagingSnapshot(in: root)
            } catch WorkspaceFailure.stagingChanged where retries < Self.staleSnapshotRetryLimit {
                retries += 1
                continue
            }
            // A missing row is a real scope change, not a reason to rescan or open another group.
            let record = try await admission.run(memory: .estimate(65_536)) {
                try StagingRows.record(for: id, in: current)
            }
            do {
                try Task.checkCancellation()
                return try await reader.stagingComparison(id.group.scope, record: record, in: current)
            } catch WorkspaceFailure.stagingChanged where retries < Self.staleSnapshotRetryLimit {
                retries += 1
            }
        }
    }

    private func show(_ id: StagingRow.ID) {
        guard active, let row = rows.byID[id], let reader else { return }
        splitWorker?.cancel()
        comparison?.cancel()
        intent = UUID()
        let request = intent
        cursor = 0
        navigation = nil
        splitError = nil
        selection = id
        preferredGroup = id.group
        presentation = nil
        error = nil
        loading = true
        // A click or Return during a refresh sets the intent for the incoming snapshot.
        guard let snapshot else { return }
        comparison = Task {
            do {
                let input = try await reader.stagingComparison(
                    id.group.scope, record: row.record, in: snapshot)
                guard request == intent else { return }
                let result = try await diff.compare(
                    before: input.before, after: input.after, options: diffOptions)
                guard request == intent else { return }
                let bytes = (input.before.utf8.count + input.after.utf8.count) * 4 + result.lines.count * 192
                let projected = try await admission.run(bytes: 8 * 1_024 * 1_024 + bytes) {
                    try TextLimits.validatePresentationRows(result.lines.lazy.map(\.text))
                    let unified = try UnifiedProjection.cancellable(result: result)
                    return CodePresentation(result: result, unified: unified)
                }
                guard request == intent else { return }
                presentation = projected
                staleSnapshotRetries = 0
                prepareSplit()
            } catch {
                guard request == intent else { return }
                if Self.isStaleSnapshot(error) {
                    retryStaleSnapshot()
                    return
                }
                self.error = error.localizedDescription
            }
            loading = false
            comparison = nil
        }
    }

    func setPreferredScope(_ group: StagingGroup, fallbackPath: String?) {
        requestedScope = group.scope
        preferredGroup = group
        preferredPath = selection == nil ? fallbackPath : nil
        // A failed listing keeps its error until a new snapshot can fulfill the request.
        guard snapshot != nil || error == nil else { return }
        applySelection()
    }

    private func applySelection() {
        let next: StagingRow.ID?
        if let requestedScope {
            next = rows.selection(
                in: requestedScope, near: selection?.path ?? preferredPath.map(rows.rawPath),
                previousGroup: selection?.group)
        } else {
            next = rows.selection(afterReplacing: selection, preferredGroup: preferredGroup)
        }
        if let next {
            if snapshot != nil { preferredPath = nil }
            show(next)
        } else {
            comparison?.cancel()
            splitWorker?.cancel()
            intent = UUID()
            selection = nil
            presentation = nil
            navigation = nil
            cursor = 0
            splitError = nil
            error = nil
            loading = snapshot == nil
        }
    }

    private func retryStaleSnapshot() {
        guard staleSnapshotRetries < Self.staleSnapshotRetryLimit else {
            error = WorkspaceFailure.stagingChanged.localizedDescription
            loading = false
            return
        }
        staleSnapshotRetries += 1
        invalidate()
        refresh()
    }

    private static func isStaleSnapshot(_ error: Error) -> Bool {
        guard let failure = error as? WorkspaceFailure else { return false }
        if case .stagingChanged = failure { return true }
        return false
    }

    func setDiffOptions(_ options: DiffOptions) {
        guard diffOptions != options else { return }
        diffOptions = options
        guard active, let selected = selection else { return }
        show(selected)
    }

    func setSplit(_ enabled: Bool) {
        guard wantsSplit != enabled else { return }
        wantsSplit = enabled
        splitWorker?.cancel()
        splitError = nil
        if enabled {
            prepareSplit()
        } else if let current = presentation {
            presentation = current.withSideBySide(nil)
        }
    }

    private func prepareSplit() {
        guard wantsSplit, let current = presentation, let result = current.diff else { return }
        splitWorker = Task {
            do {
                let projection = try await admission.run(
                    bytes: current.estimatedCacheBytes + result.lines.count * 256
                ) {
                    try SideBySideProjection.cancellable(result: result)
                }
                guard !Task.isCancelled, presentation?.id == current.id else { return }
                presentation = current.withSideBySide(projection)
            } catch {
                guard !Task.isCancelled, presentation?.id == current.id else { return }
                splitError = error.localizedDescription
            }
        }
    }

    func navigate(_ delta: Int) {
        guard let starts = presentation?.hunkStarts, !starts.isEmpty else { return }
        cursor = (cursor + delta % starts.count + starts.count) % starts.count
        navigation = CodeNavigation.hunk(index: cursor, unifiedRow: starts[cursor])
    }

    func applyNavigation(_ value: CodeNavigation) {
        navigation = value
    }
}
