import Combine
import Foundation
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import OSLog

public enum ChangesIndicator: Equatable {
    case hidden, checking, unavailable, clean
    case count(Int)
    case partial(Int)
}

@MainActor public final class WorkspaceModel: ObservableObject {
    @Published public private(set) var changedFiles: [ProjectFile] = []
    private var changedFilesRevision = UUID()
    private var publishedChanges: FileListing? { repositoryChangesSession.listing }
    var quickOpenListing: FileListing? {
        if staging.active { return staging.rows.searchableFiles }
        return showsDiff ? repositoryChangesSession.listing : fileTreeSession.listing
    }
    var quickOpenRevision: UUID {
        staging.active
            ? staging.rows.searchableFiles.id : (showsDiff ? changedFilesRevision : fileTreeRevision)
    }
    @Published public private(set) var changesError: String?
    @Published public private(set) var changesWarning: String?
    let repositoryChangesSession: RepositoryChangesSession
    private var repositoryChangesObservation: AnyCancellable?
    @Published public private(set) var history: [FileCommit] = []
    @Published public private(set) var historyError: String?
    let fileHistorySession: FileHistorySession
    private var fileHistoryObservation: AnyCancellable?
    @Published var tabs = EditorTabs()
    @Published var sideTabs = EditorTabs()
    @Published var focusesSideEditor = false
    @Published var graphOnSide = false
    @Published var sideLeads = false
    let editorDrag = EditorDragSession()
    var hasSideGroup: Bool { sideTabs.active != nil || (graphOnSide && historyTab != .closed) }
    func graphVisible(side: Bool) -> Bool { isGitLogPresented && graphOnSide == side }
    @Published private(set) var comparisonTabRevision = UUID()
    @Published var inspectedGraphCommit: FileCommit?
    var inspectedParent: String?
    private let fileObserver: any FileObserving
    enum HistoryTab { case closed, background, active }
    @Published private(set) var historyTab: HistoryTab = .closed
    public var isGitLogPresented: Bool { historyTab == .active }
    let repositoryHistorySession: RepositoryHistorySession
    var graphLayout: CommitGraphLayout { repositoryHistorySession.graphLayout }
    @Published public private(set) var repositoryHistory: [FileCommit] = []
    @Published public private(set) var repositoryHistoryError: String?
    @Published public private(set) var repositoryHistoryIsLoading = false
    @Published public private(set) var repositoryHistoryHasMore = false
    @Published public private(set) var repositoryHistoryLimitReached = false
    @Published private(set) var repositoryHistoryHeadReference: String?
    @Published private(set) var repositoryReferences: [RepositoryReference] = []
    @Published private(set) var repositoryReferencesAreLimited = false
    @Published private(set) var repositoryHistoryFilter = RepositoryHistoryFilter()
    var repositoryHistoryHead: String? { repositoryHistorySession.headCommit }
    private var repositoryHistoryObservation: AnyCancellable?
    private var isFileHistoryPresented = false
    private var historyRefreshRequested = false
    @Published private(set) var fileTree: FileTreeNode.Children = .empty
    @Published private(set) var fileTreeRevision = UUID()
    @Published public private(set) var branchLabel = L10n.text("Local folder")
    private let rootSession = WorkspaceRootSession()
    private var rootSessionObservation: AnyCancellable?
    private var rootState: WorkspaceRootSession.State { rootSession.state }
    public var root: URL? { rootSession.root }
    var displayedRoot: URL? { rootSession.displayedRoot }
    var folderOpenError: String? {
        guard case .requested = rootState else { return nil }
        return error
    }
    private var rootIdentity: WorkspaceRootIdentity? { rootSession.rootIdentity }
    @Published public private(set) var files: [ProjectFile] = []
    private let documentSession = WorkspaceDocumentSession()
    private var documentSessionObservations = Set<AnyCancellable>()
    @Published public private(set) var selected: String?
    @Published public private(set) var presentation: CodePresentation?
    @Published public private(set) var isPresentationStale = false
    @Published public private(set) var filePreview: FilePreviewState = .none
    @Published public private(set) var error: String?
    @Published public private(set) var isUpdating = false
    @Published public private(set) var isRefreshingFiles = false
    @Published public private(set) var monitoringAvailable = false
    @Published public private(set) var repositorySupportsChanges = false
    public var changesIndicator: ChangesIndicator {
        guard root != nil, repositorySupportsChanges || showsDiff else { return .hidden }
        if changesError != nil || !monitoringAvailable { return .unavailable }
        if isRefreshingFiles { return .checking }
        guard changesRevision != nil else { return .unavailable }
        if changesWarning != nil { return .partial(changedFiles.count) }
        return changedFiles.isEmpty ? .clean : .count(changedFiles.count)
    }
    var cleanChangesTitle: String {
        if changesRevision?.hasPrefix("unborn:") == true { return L10n.text("No files to review yet") }
        return L10n.text("No diff from the last commit")
    }
    /// The last complete nonempty count can stay visible while a newer scan is pending.
    /// It must never outlive an error or stand in for a successfully refreshed result.
    var previousChangesBadgeCount: Int? {
        guard changesRevision != nil, changesError == nil, monitoringAvailable, !changedFiles.isEmpty
        else { return nil }
        return changedFiles.count
    }
    public var syntaxLimited: Bool { presentation?.syntaxLimited ?? false }
    @Published public private(set) var fileListingWarning: String?
    @Published public private(set) var baselineLabel = "HEAD"
    var displayedBaselineLabel: String? { baseline == nil ? nil : baselineLabel }
    @Published public private(set) var showsDiff = false
    @Published public private(set) var navigation: CodeNavigation?
    @Published public private(set) var hunkCursor = 0
    public var reviewed: Bool {
        selected.map { canReview && repositoryChangesSession.isReviewed($0) } ?? false
    }

    public func isReviewed(_ path: String) -> Bool { repositoryChangesSession.isReviewed(path) }
    @Published public private(set) var expandsContext = false
    @Published public private(set) var isPreparingSideBySide = false
    @Published public private(set) var sideBySidePreparationError: String?
    public private(set) var sideBySideEnabled = false
    private var displayedColumns: [CodeDiffSide?: (owner: UUID, presentation: UUID)] = [:]

    func columnDisplayChanged(_ side: CodeDiffSide?, owner: UUID, presentation id: UUID?) {
        if let id {
            guard showsDiff, sideBySideEnabled == (side != nil), presentation?.id == id,
                side == nil || presentation?.sideBySide != nil
            else { return }
            if displayedColumns[side]?.owner == owner && displayedColumns[side]?.presentation == id { return }
            displayedColumns[side] = (owner, id)
        } else {
            guard displayedColumns[side]?.owner == owner else { return }
            displayedColumns.removeValue(forKey: side)
        }
        objectWillChange.send()
    }

    private var displayReadyForReview: Bool {
        guard visible, !graphVisible(side: false), let presentation else { return false }
        guard sideBySideEnabled else { return displayedColumns[nil]?.presentation == presentation.id }
        guard presentation.sideBySide != nil,
            !isPreparingSideBySide, sideBySidePreparationError == nil
        else { return false }
        return displayedColumns[.before]?.presentation == presentation.id
            && displayedColumns[.after]?.presentation == presentation.id
    }

    private let sideBySideSession: SideBySideProjectionSession
    private let openSession = WorkspaceOpenSession()
    private let workspace: any WorkspaceReading
    let editorThemes: EditorThemeSettings
    private let syntax: any SyntaxProviding
    private let diff: any DiffComputing
    private let fileLoadSession: WorkspaceFileLoadSession
    let staging: StagingSession
    private var stagingObservation: AnyCancellable?
    private let projectionWork: ProjectionWork
    let navigationIndices: NavigationIndexStore
    let processingAdmission: WorkAdmission
    let editorContentIndexCache: EditorContentIndexCache
    let thumbnailDisplay: ThumbnailDisplayStore
    let outlineProjectionCache: OutlineProjectionCache?
    private let observationSession: WorkspaceObservationSession
    private var monitoringRetry: Task<Void, Never>?
    private let listingSession = WorkspaceListingSession()
    private let fileTreeSession = FileTreeSession()
    private var completeListing: FileListing? { fileTreeSession.completeListing }
    private var visible = true
    private let comparisonSession: WorkspaceComparisonSession
    private var comparisonValidation: UUID { comparisonSession.validation }
    private var confirmedComparisonGeneration: UUID? { comparisonSession.confirmedGeneration }
    private var projectEpoch: UUID { rootSession.epoch }
    private var refinementWorker: Task<Void, Never>?
    private struct DiffRefinement {
        let stamp: PresentationStamp
        var completed: (presentation: CodePresentation, limited: Bool)?
    }
    private var diffRefinement: DiffRefinement?
    private let selectedRefreshSession = WorkspaceSelectedRefreshSession()
    private let previews: PreviewCache
    private(set) var previewWorkspace: OpenedWorkspaceRoot?
    private var baseline: WorkspaceBaselineSelection? { comparisonSession.baseline }
    private var changesRevision: String? { repositoryChangesSession.revision }
    private let openSignposter = OSSignposter(subsystem: "app.loffo", category: "Workspace")

    public init(
        workspace: any WorkspaceReading, syntax: any SyntaxProviding, diff: any DiffComputing,
        observer: any FileObserving, previews: PreviewCache = PreviewCache(),
        videoPreviewProvider: (any VideoPreviewProviding)? = nil,
        appReadAdmission: WorkAdmission = WorkAdmission(maximumJobs: 4, maximumBytes: 4),
        baselineAdmission: WorkAdmission = WorkAdmission(maximumJobs: 8, maximumBytes: 64 * 1_024 * 1_024),
        retainedBytes: RetainedByteLedger = RetainedByteLedger(),
        processingAdmission: WorkAdmission = WorkAdmission(),
        navigationIndices: NavigationIndexStore? = nil,
        editorContentIndexCache: EditorContentIndexCache? = nil,
        outlineProjectionCache: OutlineProjectionCache? = nil,
        thumbnailDisplay: ThumbnailDisplayStore? = nil,
        editorThemes: EditorThemeSettings? = nil
    ) {
        self.staging = StagingSession(
            reader: workspace as? any WorkspaceStagingReading, diff: diff, admission: processingAdmission)
        self.fileObserver = observer
        self.workspace = workspace
        self.editorThemes =
            editorThemes ?? EditorThemeSettings(workspace: workspace, admission: processingAdmission)
        self.syntax = syntax
        self.diff = diff
        self.observationSession = WorkspaceObservationSession(observer: observer)
        let repositoryChangesSession = RepositoryChangesSession()
        self.repositoryChangesSession = repositoryChangesSession
        self.previews = previews
        self.fileLoadSession = WorkspaceFileLoadSession(
            workspace: workspace, videoProvider: videoPreviewProvider, appAdmission: appReadAdmission)
        self.thumbnailDisplay = thumbnailDisplay ?? ThumbnailDisplayStore(admission: processingAdmission)
        self.processingAdmission = processingAdmission
        self.navigationIndices = navigationIndices ?? NavigationIndexStore(admission: processingAdmission)
        self.editorContentIndexCache =
            editorContentIndexCache
            ?? EditorContentIndexCache(admission: processingAdmission)
        self.outlineProjectionCache = outlineProjectionCache
        let projectionWork = ProjectionWork(admission: processingAdmission)
        self.projectionWork = projectionWork
        self.comparisonSession = WorkspaceComparisonSession(
            reader: workspace, diff: diff, previews: previews, baselineAdmission: baselineAdmission,
            projectionWork: projectionWork, retainedBytes: retainedBytes)
        self.sideBySideSession = SideBySideProjectionSession(work: projectionWork)
        let fileHistorySession = FileHistorySession(workspace: workspace, previewCache: previews)
        self.fileHistorySession = fileHistorySession
        let repositoryHistorySession = RepositoryHistorySession(
            workspace: workspace, projectionWork: projectionWork)
        self.repositoryHistorySession = repositoryHistorySession
        self.stagingObservation = staging.objectWillChange.sink { [weak self] in self?.objectWillChange.send()
        }
        self.fileHistoryObservation = fileHistorySession.didUpdate.sink {
            [weak self, weak fileHistorySession] in
            guard let self, let fileHistorySession else { return }
            self.history = fileHistorySession.commits
            self.historyError = fileHistorySession.error
        }
        self.repositoryHistoryObservation = repositoryHistorySession.didUpdate.sink {
            [weak self, weak repositoryHistorySession] in
            guard let self, let repositoryHistorySession else { return }
            self.repositoryHistory = repositoryHistorySession.commits
            self.repositoryHistoryError = repositoryHistorySession.error
            self.repositoryHistoryIsLoading = repositoryHistorySession.isLoading
            self.repositoryHistoryHasMore = repositoryHistorySession.hasMore
            self.repositoryHistoryLimitReached = repositoryHistorySession.isLimited
            self.repositoryHistoryHeadReference = repositoryHistorySession.headReference
            self.repositoryReferences = repositoryHistorySession.references
            self.repositoryReferencesAreLimited = repositoryHistorySession.referencesAreLimited
            self.repositoryHistoryFilter = repositoryHistorySession.filter
        }
        self.repositoryChangesObservation = repositoryChangesSession.didUpdate.sink {
            [weak self, weak repositoryChangesSession] in
            guard let self, let repositoryChangesSession else { return }
            if self.changedFilesRevision != repositoryChangesSession.filesRevision {
                self.changedFiles = repositoryChangesSession.files
                self.changedFilesRevision = repositoryChangesSession.filesRevision
            }
            self.changesError = repositoryChangesSession.error
            self.changesWarning = repositoryChangesSession.warning
        }
        self.rootSessionObservation = rootSession.didUpdate.sink { [weak self] in
            self?.objectWillChange.send()
        }
        documentSession.$selected.sink { [weak self] in self?.selected = $0 }
            .store(in: &documentSessionObservations)
        documentSession.$presentation.sink { [weak self] in self?.presentation = $0 }
            .store(in: &documentSessionObservations)
        documentSession.$isPresentationStale.sink { [weak self] in self?.isPresentationStale = $0 }
            .store(in: &documentSessionObservations)
        documentSession.$filePreview.sink { [weak self] in self?.filePreview = $0 }
            .store(in: &documentSessionObservations)
        documentSession.$navigation.sink { [weak self] in self?.navigation = $0 }
            .store(in: &documentSessionObservations)
        documentSession.$hunkCursor.sink { [weak self] in self?.hunkCursor = $0 }
            .store(in: &documentSessionObservations)
    }

    public func open(_ requestedURL: URL) async {
        guard !Task.isCancelled else { return }
        endWorkspaceSession()
        let epoch = projectEpoch
        let openInterval = openSignposter.beginInterval("workspaceOpen")
        defer { openSignposter.endInterval("workspaceOpen", openInterval) }
        rootSession.request(requestedURL)
        openSession.begin(epoch: epoch)
        let task = Task { await openWorkspace(requestedURL, epoch: epoch) }
        openSession.install(task, for: epoch)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        openSession.clearTask(for: epoch)
    }

    private func openWorkspace(_ requestedURL: URL, epoch: UUID) async {
        defer {
            openSession.finish(for: epoch)
        }
        guard projectEpoch == epoch, !Task.isCancelled else { return }
        var listingEpoch = listingSession.generation
        let opened: OpenedWorkspaceRoot
        do {
            opened = try await traceWorkspaceStage("openWorkspaceRoot") {
                try await workspace.openRoot(at: requestedURL)
            }
            try Task.checkCancellation()
        } catch {
            guard projectEpoch == epoch else { return }
            bindPreviewWorkspace(nil)
            if !(error is CancellationError) { self.error = error.localizedDescription }
            return
        }
        guard projectEpoch == epoch else { return }
        let url = opened.url
        bindPreviewWorkspace(opened)
        guard rootSession.publishOpened(opened, for: epoch) else { return }
        await traceWorkspaceStage("rootWatcherSetup") {
            await observationSession.observeWorkspace(url) { [weak self] change in
                guard let self, self.projectEpoch == epoch else { return }
                self.workspaceChanged(change)
            } onStatusChange: { [weak self] in
                guard let self, self.projectEpoch == epoch else { return }
                self.updateMonitoringStatus()
            }
        }
        guard projectEpoch == epoch else { return }
        updateMonitoringStatus()
        do {
            let metadataRoots = try await traceWorkspaceStage("repositoryRootDiscovery") {
                try await workspace.repositoryObservationRoots(in: url)
            }
            guard projectEpoch == epoch else { return }
            let rootPath = url.path
            var observedPaths = [rootPath]
            for metadataRoot in metadataRoots.sorted(by: { $0.path.count < $1.path.count }) {
                let path = metadataRoot.path
                guard
                    !observedPaths.contains(where: { observed in
                        path == observed
                            || path.hasPrefix(observed.hasSuffix("/") ? observed : observed + "/")
                    })
                else { continue }
                await traceWorkspaceStage("metadataWatcherSetup") {
                    await observationSession.observeWorkspace(metadataRoot) { [weak self] change in
                        guard let self, self.projectEpoch == epoch else { return }
                        if url.path.hasPrefix(metadataRoot.path + "/"),
                            !Self.affectsNestedProject(change, project: url, ancestor: metadataRoot)
                        {
                            return
                        }
                        self.workspaceChanged(change)
                    } onStatusChange: { [weak self] in
                        guard let self, self.projectEpoch == epoch else { return }
                        self.updateMonitoringStatus()
                    }
                }
                guard projectEpoch == epoch else { return }
                observedPaths.append(path)
            }
            if !metadataRoots.isEmpty {
                while true {
                    listingEpoch = listingSession.generation
                    let watchesReady = try await traceWorkspaceStage("repositoryFileWatchBinding") {
                        try await bindStableRepositoryFiles(
                            in: url, epoch: epoch, generation: listingEpoch)
                    }
                    guard watchesReady else {
                        guard projectEpoch == epoch else { return }
                        continue
                    }
                    guard projectEpoch == epoch else { return }
                    guard listingSession.generation == listingEpoch else { continue }
                    break
                }
            }

            var listing: FileListing
            var branch: String
            var fileIndex: FileTreeSnapshot
            while true {
                openSession.beginInitialListing(for: epoch)
                listingEpoch = listingSession.generation
                listing = try await traceWorkspaceStage("initialFileListing") {
                    try await workspace.files(in: url)
                }
                guard projectEpoch == epoch else { return }
                if shouldRestartInitialListing(after: listingEpoch) { continue }
                try await validateWorkspaceRootIdentity(
                    url, epoch: epoch, failure: .workspaceRootChangedWhileOpening)
                branch =
                    listing.usesGitIgnore
                    ? try await traceWorkspaceStage("branchLookup") { try await workspace.branch(in: url) }
                    : L10n.text("Local folder")
                guard projectEpoch == epoch else { return }
                if shouldRestartInitialListing(after: listingEpoch) { continue }
                if metadataRoots.isEmpty, listing.usesGitIgnore {
                    let watchesReady = try await traceWorkspaceStage("repositoryFileWatchBinding") {
                        try await bindStableRepositoryFiles(
                            in: url, epoch: epoch, generation: listingEpoch)
                    }
                    guard watchesReady else {
                        guard projectEpoch == epoch else { return }
                        continue
                    }
                    guard projectEpoch == epoch else { return }
                    if shouldRestartInitialListing(after: listingEpoch) { continue }
                }
                fileIndex = try await traceWorkspaceStage("initialFileTreeProjection") {
                    try await navigationIndices.snapshot(for: listing, previous: nil)
                }
                guard projectEpoch == epoch else { return }
                if shouldRestartInitialListing(after: listingEpoch) { continue }
                try await validateWorkspaceRootIdentity(
                    url, epoch: epoch, failure: .workspaceRootChangedWhileOpening)
                guard projectEpoch == epoch else { return }
                if shouldRestartInitialListing(after: listingEpoch) { continue }
                break
            }

            let needsFollowupListing = openSession.needsFollowupListing(
                for: epoch, capturedGeneration: listingEpoch, currentGeneration: listingSession.generation)
            branchLabel = branch
            repositorySupportsChanges = listing.usesGitIgnore
            publishFileTree(fileIndex)
            fileListingWarning = warning(for: listing)
            if listing.usesGitIgnore || showsDiff || needsFollowupListing {
                if openSession.hasContentChanges(for: epoch) { workspace.invalidateRepositoryScans(in: url) }
                enqueueListingRefresh(
                    immediate: true,
                    initialListing: needsFollowupListing ? nil : listing,
                    full: needsFollowupListing)
            }
        } catch is CancellationError {
            return
        } catch {
            guard projectEpoch == epoch, listingSession.generation == listingEpoch else { return }
            if Self.isWorkspaceRootReplacement(error) {
                invalidateWorkspaceAfterRootReplacement(url)
                return
            }
            if let failure = error as? WorkspaceFailure,
                case .workspaceRootTemporarilyUnavailable = failure
            {
                noteWorkspaceRootTemporarilyUnavailable()
            }
            self.error = error.localizedDescription
        }
    }

    private func traceWorkspaceStage<Value>(
        _ name: StaticString, operation: () async throws -> Value
    ) async rethrows -> Value {
        let interval = openSignposter.beginInterval(name)
        defer { openSignposter.endInterval(name, interval) }
        return try await operation()
    }

    private func validateWorkspaceRootIdentity(
        _ url: URL, epoch: UUID, failure: WorkspaceFailure = .workspaceRootChanged
    ) async throws {
        guard let expected = rootIdentity else { return }
        let actual = try await workspace.rootIdentity(at: url)
        guard projectEpoch == epoch else { throw CancellationError() }
        guard actual == expected else { throw failure }
    }

    public func select(_ path: String) {
        guard let root, let previewWorkspace else { return }
        do {
            _ = try WorkspaceRelativePath.components(of: path)
        } catch {
            self.error = error.localizedDescription
            return
        }
        tabs.open(EditorDestination(path: path, kind: showsDiff ? .changes : .source))
        releaseVideoPreview()
        sideBySideSession.cancel()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        supersedeWorker()
        comparisonSession.clearBaseline()
        documentSession.beginSelection(path)
        resetFileHistory()
        if isFileHistoryPresented { refreshHistory(in: root, path: path) }
        error = nil
        documentSession.setPresentation(cachedPresentation(path: path))
        if PreviewMediaKind.classify(path: path) == .image,
            let cached = previews.imageValue(workspace: previewWorkspace, path: path)
        {
            documentSession.setPreview(.image(cached))
        } else if PreviewMediaKind.classify(path: path) == .pdf,
            let cached = previews.pdfValue(workspace: previewWorkspace, path: path)
        {
            documentSession.setPreview(.pdf(cached))
        } else {
            documentSession.setPreview(.none)
        }
        let isPolicyPath = Self.isRepositoryPolicyPath(path)
        observationSession.observeSelectedFile(
            root.appendingPathComponent(path),
            onChange: { [weak self] change in
                guard let self, self.selected == path else { return }
                self.enqueueSelectedRefresh(reason: isPolicyPath ? .validate : .file(change))
            },
            onStatusChange: { [weak self] in
                guard let self, self.selected == path else { return }
                self.updateMonitoringStatus()
            })
        updateMonitoringStatus()
        refresh(immediate: true)
    }

    private func updateMonitoringStatus() {
        monitoringAvailable = observationSession.isMonitoringAvailable
        if !monitoringAvailable { repositoryChangesSession.invalidateReviews() }
        if !monitoringAvailable && root != nil { scheduleMonitoringRetry() }
    }

    private func noteWorkspaceRootTemporarilyUnavailable() {
        observationSession.noteRootTemporarilyUnavailable()
        monitoringAvailable = observationSession.isMonitoringAvailable
        repositoryChangesSession.invalidateReviews()
        scheduleMonitoringRetry()
    }

    private func warning(for listing: FileListing) -> String? {
        if listing.issue == .gitUnavailable { return WorkspaceFailure.gitUnavailable.localizedDescription }
        if listing.issue == .gitListingFailed {
            return L10n.text("Git file listing failed. Showing a limited filesystem listing.")
        }
        return listing.isLimited ? L10n.text("The file listing is incomplete.") : nil
    }

    private func scheduleMonitoringRetry() {
        guard monitoringRetry == nil else { return }
        let epoch = projectEpoch
        monitoringRetry = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, self.projectEpoch == epoch else { return }
                if let root = self.root, self.rootIdentity != nil {
                    do {
                        try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                        self.rootSession.confirmRootAvailable()
                        self.observationSession.confirmRootAvailable()
                    } catch is CancellationError {
                        return
                    } catch let failure as WorkspaceFailure {
                        if case .workspaceRootTemporarilyUnavailable = failure {
                            if self.rootSession.recordMissingRootRetry() {
                                self.invalidateWorkspaceAfterRootReplacement(root)
                                return
                            }
                            continue
                        }
                        if Self.isWorkspaceRootReplacement(failure) {
                            self.invalidateWorkspaceAfterRootReplacement(root)
                            return
                        }
                        self.error = failure.localizedDescription
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                await self.observationSession.retryAll()
                self.observationSession.confirmRootAvailable()
                guard self.projectEpoch == epoch else { return }
                self.updateMonitoringStatus()
                if self.monitoringAvailable {
                    self.monitoringRetry = nil
                    self.refreshFiles(immediate: true)
                    return
                }
            }
        }
    }

    public func setFileHistoryPresented(_ presented: Bool) {
        guard isFileHistoryPresented != presented else { return }
        isFileHistoryPresented = presented
        resetFileHistory()
        if presented, let root, let selected { refreshHistory(in: root, path: selected) }
    }

    private func resetFileHistory() {
        fileHistorySession.reset()
    }

    private func refreshHistory(in root: URL, path: String, allowCache: Bool = true) {
        guard let previewWorkspace, let cacheGeneration = previews.generation(for: previewWorkspace)
        else { return }
        let epoch = projectEpoch
        let canUseCache = allowCache && monitoringAvailable && !historyRefreshRequested
        fileHistorySession.load(
            in: root, path: path, epoch: epoch, openedWorkspace: previewWorkspace,
            revision: changesRevision, cacheGeneration: cacheGeneration, allowCache: canUseCache,
            isCurrent: { [weak self] epoch, path in
                self?.projectEpoch == epoch && self?.selected == path
            },
            validateRoot: { [weak self] root, epoch in
                guard let self else { throw CancellationError() }
                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
            },
            handleFailure: { [weak self] error, root, epoch in
                guard let self, self.projectEpoch == epoch else { return true }
                if let failure = error as? WorkspaceFailure,
                    case .workspaceRootTemporarilyUnavailable = failure
                {
                    self.noteWorkspaceRootTemporarilyUnavailable()
                }
                if Self.isWorkspaceRootReplacement(error) {
                    self.invalidateWorkspaceAfterRootReplacement(root)
                    return true
                }
                return false
            })
    }

    public func setGitLogPresented(_ presented: Bool) {
        if presented && historyTab == .closed { graphOnSide = focusesSideEditor && hasSideGroup }
        let tab: HistoryTab = presented ? .active : .closed
        let resumesGraph = historyTab == .background
        guard historyTab != tab, !presented || showsDiff || resumesGraph else { return }
        historyTab = tab
        if !presented && graphOnSide {
            graphOnSide = false
            sideLeads = false
        }
        focusesSideEditor = graphOnSide && (presented || sideTabs.active != nil)
        if !presented {
            inspectedGraphCommit = nil
            inspectedParent = nil
        }
        if presented {
            loadRepositoryHistory(reset: true, revalidate: resumesGraph && !repositoryHistory.isEmpty)
        } else {
            resetRepositoryHistory()
            if !graphOnSide, selected == nil, let active = tabs.active,
                active.kind == .source || active.kind == .changes
            {
                openEditor(active)
            }
        }
    }

    func placeGraph(toSide side: Bool) {
        graphOnSide = side
        focusesSideEditor = side
        if !isGitLogPresented { setGitLogPresented(true) }
    }

    func showDocumentTab(side: Bool = false) {
        guard graphVisible(side: side) else { return }
        historyTab = .background
        repositoryHistorySession.suspend()
    }

    func historicalPatch(_ commit: FileCommit, parent: String?, path: String) async throws -> CodePresentation
    {
        let patch = try await withCommitInspector(requiresGraph: false) {
            try await $0.commitPatch(in: $1, commit: commit, parent: parent, path: path)
        }
        return try await projectionWork.run(bytes: 2 * 1024 * 1024) {
            try CommitPatchPresentation.make(patch)
        }
    }

    func withCommitInspector<T: Sendable>(
        requiresGraph: Bool = true, _ operation: (any CommitInspecting, URL) async throws -> T
    ) async throws -> T {
        guard !requiresGraph || isGitLogPresented, let root,
            let inspector = workspace as? any CommitInspecting
        else {
            throw WorkspaceFailure.unavailable("Commit details are unavailable.")
        }
        let epoch = projectEpoch
        try await validateWorkspaceRootIdentity(root, epoch: epoch)
        try Task.checkCancellation()
        let value = try await operation(inspector, root)
        try await validateWorkspaceRootIdentity(root, epoch: epoch)
        try Task.checkCancellation()
        guard epoch == projectEpoch, !requiresGraph || isGitLogPresented else { throw CancellationError() }
        return value
    }

    var hasVisibleComparisonTab: Bool {
        if !graphVisible(side: false), !staging.active, case .index = tabs.active?.kind { return true }
        guard !graphVisible(side: true), let kind = sideTabs.active?.kind else { return false }
        if case .index = kind { return true }
        return kind == .changes
    }

    private static func validateTextChange(_ selectedChange: ProjectFile?) throws {
        if selectedChange?.changeKind == .conflicted {
            throw WorkspaceFailure.unsupportedComparison(
                "This file has unresolved Git conflicts. Resolve them before reviewing the change.")
        }
        if selectedChange?.hasUnsupportedGitType == true {
            throw WorkspaceFailure.unsupportedComparison(
                "Symbolic links and submodules cannot be reviewed as text files.")
        }
        if selectedChange?.hasModeChange == true {
            throw WorkspaceFailure.unsupportedComparison(
                "File mode changes are not yet supported. This change cannot be reviewed here.")
        }
    }

    func tabComparison(_ destination: EditorDestination) async throws -> CodePresentation {
        guard let opened = previewWorkspace else { throw CancellationError() }
        let epoch = projectEpoch
        try await validateWorkspaceRootIdentity(opened.url, epoch: epoch)
        let input: ComparisonInput
        var lease: BaselineLease?
        defer { withExtendedLifetime(lease) {} }
        switch destination.kind {
        case .changes:
            let change = repositoryChangesSession.file(atPath: destination.path)
            try Self.validateTextChange(change)
            guard let generation = previews.generation(for: opened) else { throw CancellationError() }
            let snapshot = try await fileLoadSession.sibling().readText(
                root: opened.url, path: destination.path, allowMissing: change?.changeKind == .deleted,
                expectedRootIdentity: opened.identity)
            try snapshot.content.validateComparisonLineEndings()
            let baseline = try await comparisonSession.loadBaseline(
                root: opened.url, path: destination.path,
                workingText: snapshot.text, changesRevision: changesRevision, openedWorkspace: opened,
                cacheGeneration: generation, isCurrent: { !Task.isCancelled && self.projectEpoch == epoch })
            lease = baseline.lease
            input = ComparisonInput(
                baseline: baseline.snapshot.content, after: snapshot.text, label: baseline.snapshot.label,
                revision: baseline.snapshot.revision)
        case .index(let id):
            guard let reader = staging.reader else {
                throw WorkspaceFailure.gitUnavailable
            }
            let snapshot = try await reader.stagingSnapshot(in: opened)
            let record = try await processingAdmission.run(memory: .estimate(65_536)) {
                try snapshot.listing.records.first { record in
                    try Task.checkCancellation()
                    switch record {
                    case .tracked(let path, _, _, _, _, _, _, _), .untracked(let path),
                        .conflict(let path, _, _, _, _, _, _):
                        return path == id.path
                    }
                }
            }
            guard let record else {
                throw WorkspaceFailure.stagingChanged
            }
            input = try await reader.stagingComparison(
                id.group == .staged ? .staged : .unstaged, record: record, in: snapshot)
        default: throw CancellationError()
        }
        try Task.checkCancellation()
        let result = try await diff.compare(before: input.before, after: input.after)
        let bytes =
            8 * 1_024 * 1_024 + (input.before.utf8.count + input.after.utf8.count) * 4 + result.lines.count
            * 192
        let value = try await projectionWork.run(bytes: bytes) {
            try TextLimits.validatePresentationRows(result.lines.lazy.map(\.text))
            return try CodePresentation(
                result: result, unified: UnifiedProjection.cancellable(result: result))
        }
        try await validateWorkspaceRootIdentity(opened.url, epoch: epoch)
        try Task.checkCancellation()
        return value
    }

    func sideReader() -> SideDocumentReader? {
        guard let previewWorkspace else { return nil }
        return SideDocumentReader(
            root: previewWorkspace, loader: fileLoadSession.sibling(), observer: fileObserver, syntax: syntax,
            cache: previews, observation: observationSession,
            statusChanged: { [weak self] in self?.updateMonitoringStatus() })
    }

    var showingHistoricalPatch: Bool {
        if !staging.active, case .patch = tabs.active?.kind { return true }
        return false
    }

    func openEditor(_ destination: EditorDestination, toSide: Bool = false) {
        if toSide {
            showDocumentTab(side: true)
            sideTabs.open(destination)
            focusesSideEditor = true
            return
        }
        focusesSideEditor = false
        showDocumentTab()
        switch destination.kind {
        case .source, .changes:
            if staging.active { setComparisonScope(nil) }
            // Change modes before selecting, without replacing the preview with the previous path.
            if showsDiff != (destination.kind == .changes) {
                detachSelectedDocument()
                setDiff(destination.kind == .changes)
            }
            if tabs.active != destination || selected?.utf8.elementsEqual(destination.path.utf8) != true {
                select(destination.path)
            }
        case .patch, .index:
            if staging.active { setComparisonScope(nil) }
            detachSelectedDocument()
            tabs.open(destination)
        }
    }

    func closeEditor(_ destination: EditorDestination, side: Bool) {
        if side {
            sideTabs.close(destination)
            if sideTabs.active == nil {
                if graphOnSide && historyTab == .background { setGitLogPresented(true) }
                focusesSideEditor = hasSideGroup
            }
            return
        }
        let wasActive = tabs.active == destination
        tabs.close(destination)
        guard wasActive else { return }
        detachSelectedDocument()
        if let next = tabs.active {
            if graphVisible(side: false) { return }
            openEditor(next)
        } else if !graphOnSide && historyTab == .background {
            setGitLogPresented(true)
        } else if historyTab == .closed, let companion = sideTabs.active {
            tabs = sideTabs
            closeSideEditor()
            openEditor(companion)
        }
    }

    func restorePrimaryAfterTransfer() {
        detachSelectedDocument()
        if graphVisible(side: false) { return }
        if let next = tabs.active {
            openEditor(next)
        } else if !graphOnSide, historyTab == .background {
            setGitLogPresented(true)
        }
    }

    func closeSideEditor() {
        if graphOnSide {
            setGitLogPresented(false)
            graphOnSide = false
        }
        sideLeads = false
        sideTabs = EditorTabs()
        focusesSideEditor = false
    }

    private func detachSelectedDocument() {
        supersedeWorker()
        selectedRefreshSession.clearPending()
        cancelRefinement()
        sideBySideSession.cancel()
        observationSession.clearSelectedFile()
        comparisonSession.clearBaseline()
        releaseVideoPreview()
        documentSession.close()
        error = nil
        isUpdating = false
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        resetFileHistory()
    }

    public func loadMoreRepositoryHistory() {
        loadRepositoryHistory(reset: false)
    }

    func setRepositoryHistoryFilter(_ filter: RepositoryHistoryFilter) {
        inspectedGraphCommit = nil
        repositoryHistorySession.setFilter(filter)
        loadRepositoryHistory(reset: true)
    }

    private func resetRepositoryHistory() {
        repositoryHistorySession.reset()
    }

    private func loadRepositoryHistory(reset: Bool, revalidate: Bool = false) {
        guard isGitLogPresented, let root else { return }
        let epoch = projectEpoch
        repositoryHistorySession.load(
            in: root, epoch: epoch, reset: reset, revalidate: revalidate,
            isCurrent: { [weak self] epoch in self?.projectEpoch == epoch },
            isPresented: { [weak self] in self?.isGitLogPresented == true },
            validateRoot: { [weak self] root, epoch in
                guard let self else { throw CancellationError() }
                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
            },
            handleFailure: { [weak self] error, root, epoch in
                guard let self, self.projectEpoch == epoch else { return true }
                if let failure = error as? WorkspaceFailure,
                    case .workspaceRootTemporarilyUnavailable = failure
                {
                    self.noteWorkspaceRootTemporarilyUnavailable()
                }
                if Self.isWorkspaceRootReplacement(error) {
                    self.invalidateWorkspaceAfterRootReplacement(root)
                    return true
                }
                return false
            })
    }

    var focusedDocumentPath: String? {
        if graphVisible(side: focusesSideEditor) { return nil }
        if focusesSideEditor { return sideTabs.active?.path }
        if !staging.active, case .index = tabs.active?.kind { return tabs.active?.path }
        if showingHistoricalPatch { return tabs.active?.path }
        return displayedDocumentPath
    }

    var displayedDocumentPath: String? {
        staging.active ? staging.selection.flatMap { staging.rows.byID[$0]?.path } : selected
    }

    #if DEBUG
        public var captureError: String? {
            staging.active ? staging.error ?? staging.splitError : error
        }

        public func stagingCapture(scope: String, path: String) -> CodePresentation? {
            staging.refresh(explicit: true)
            guard let group = StagingGroup(rawValue: scope), staging.active,
                let row = staging.rows.sections[group]?.first(where: { $0.path == path })
            else { return nil }
            if staging.selection != row.id {
                staging.select(row.id)
                return nil
            }
            return staging.presentation
        }
    #endif

    var comparisonScope: StagingGroup? {
        guard staging.active else { return nil }
        return staging.selection?.group ?? staging.preferredGroup ?? .staged
    }

    func setComparisonScope(_ group: StagingGroup?) {
        guard showsDiff else { return }
        if let group {
            guard group == .staged || group == .unstaged,
                let previewWorkspace, staging.reader != nil
            else { return }
            showDocumentTab()
            if staging.active {
                staging.setPreferredScope(group, fallbackPath: selected)
            } else {
                supersedeWorker()
                invalidateComparisonWork()
                cancelRefinement()
                isUpdating = false
                staging.open(previewWorkspace, preferredPath: selected, preferredGroup: group)
            }
            return
        }
        guard staging.active else { return }
        showDocumentTab()
        staging.close()
        refresh(immediate: true)
    }

    public func setStagingPresented(_ enabled: Bool) {
        setComparisonScope(enabled ? .staged : nil)
    }

    public func setDiff(_ enabled: Bool) {
        guard folderOpenError == nil, showsDiff != enabled else { return }
        supersedeWorker()
        sideBySideSession.cancel()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        if !enabled { staging.close() }
        showsDiff = enabled
        if let selected { tabs.open(EditorDestination(path: selected, kind: enabled ? .changes : .source)) }
        documentSession.setHunkCursor(0)
        documentSession.setNavigation(nil)
        if !enabled { showDocumentTab() }
        refreshFiles(immediate: true)
        documentSession.resetPublication()
        comparisonSession.clearBaseline()
        error = nil
        documentSession.setStale(false)
        documentSession.setPresentation(selected.flatMap { cachedPresentation(path: $0) })
        refresh(immediate: true)
    }

    public func setSideBySideEnabled(_ enabled: Bool) {
        guard sideBySideEnabled != enabled else { return }
        staging.setSplit(enabled)
        displayedColumns.removeAll()
        sideBySideEnabled = enabled
        sideBySideSession.cancel()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        guard let current = presentation, showsDiff else { return }
        if enabled {
            if current.comparisonSyntax != nil, documentSession.acceptedPublication != nil {
                prepareSideBySideProjection()
            } else {
                isPreparingSideBySide = current.diff != nil
            }
        } else if current.sideBySide != nil {
            documentSession.setPresentation(current.withSideBySide(nil))
            if let previewWorkspace, let generation = previews.generation(for: previewWorkspace) {
                cachePresentation(
                    path: selected ?? "", version: documentSession.acceptedPublication?.contentVersion ?? 0,
                    generation: generation)
            }
        }
    }

    private func prepareSideBySideProjection() {
        guard sideBySideEnabled, showsDiff, let current = presentation, let result = current.diff,
            let comparisonSyntax = current.comparisonSyntax, let previewWorkspace, let selected,
            let stamp = documentSession.acceptedPublication
        else { return }
        guard let cacheGeneration = previews.generation(for: previewWorkspace) else { return }
        let intent = documentSession.publicationIntent
        let generation = documentSession.currentRefreshGeneration
        let presentationID = current.id
        isPreparingSideBySide = true
        sideBySidePreparationError = nil
        sideBySideSession.prepare(result: result, syntax: comparisonSyntax) { [weak self] result in
            guard let self, self.sideBySideEnabled, self.showsDiff,
                self.documentSession.publicationIntent == intent,
                self.documentSession.currentRefreshGeneration == generation,
                self.presentation?.id == presentationID
            else { return }
            switch result {
            case .success(let projection):
                self.documentSession.setPresentation(current.withSideBySide(projection))
                self.isPreparingSideBySide = false
                self.cachePresentation(
                    path: selected, version: stamp.contentVersion, generation: cacheGeneration)
            case .failure(let message):
                self.isPreparingSideBySide = false
                self.sideBySidePreparationError = message
            }
        }
    }

    private enum SelectedRefreshReason {
        case validate
        case file(ObservedFileChange)
        case repositoryContents

        var preservesComparisonWork: Bool {
            switch self {
            case .file(.contents), .repositoryContents: true
            case .validate, .file(.requiresValidation): false
            }
        }
    }

    public func refresh(immediate: Bool = false, selectedFileChanged: Bool = false) {
        enqueueSelectedRefresh(
            immediate: immediate, reason: selectedFileChanged ? .file(.requiresValidation) : .validate)
    }

    private func enqueueSelectedRefresh(immediate: Bool = false, reason: SelectedRefreshReason) {
        guard selected != nil else { return }
        if case .file = reason {
            if let selected { repositoryChangesSession.requireReviewValidation(for: selected) }
            releaseVideoPreview()
            documentSession.setPreview(.none)
        }
        sideBySideSession.cancel()
        isPreparingSideBySide =
            sideBySideEnabled && showsDiff
            && presentation?.diff != nil && presentation?.sideBySide == nil
        sideBySidePreparationError = nil
        updateMonitoringStatus()
        documentSession.invalidateRefresh()
        if !showsDiff || documentSession.acceptedPublication == nil { cancelRefinement() }
        if !reason.preservesComparisonWork { invalidateComparisonWork() }
        selectedRefreshSession.enqueue(immediate: immediate)
        startSelectedRefreshIfNeeded(immediate: immediate)
    }

    private func startSelectedRefreshIfNeeded(immediate: Bool = false) {
        selectedRefreshSession.startIfNeeded(
            immediate: immediate,
            isEnabled: { [weak self] in self?.staging.active == false },
            isVisible: { [weak self] in self?.visible == true },
            generation: { [weak self] in self?.documentSession.currentRefreshGeneration ?? UUID() },
            validation: { [weak self] in self?.comparisonValidation ?? UUID() },
            setWorking: { [weak self] in self?.isUpdating = $0 },
            cancelActiveRead: { [weak self] in self?.fileLoadSession.cancelActiveRead() },
            run: { [weak self] in await self?.updateSelected() })
    }

    private func invalidateComparisonWork() {
        comparisonSession.invalidate()
    }

    private func cancelRefinement() {
        refinementWorker?.cancel()
        refinementWorker = nil
        diffRefinement = nil
    }

    private func supersedeWorker() {
        selectedRefreshSession.supersede { [weak self] in self?.fileLoadSession.cancelActiveRead() }
    }

    private func updateSelected() async {
        guard let root, let selected, let previewWorkspace else { return }
        let intent = documentSession.publicationIntent
        let generation = documentSession.currentRefreshGeneration
        let validation = comparisonValidation
        let epoch = projectEpoch
        let comparison = showsDiff
        let selectedChange = repositoryChangesSession.file(atPath: selected)
        guard let cacheGeneration = previews.generation(for: previewWorkspace) else { return }
        isUpdating = true
        do {
            if comparison && changesError != nil {
                documentSession.setPresentation(nil)
                documentSession.setStale(false)
                return
            }
            if comparison { try Self.validateTextChange(selectedChange) }
            let isDeleted = comparison && selectedChange?.changeKind == .deleted
            if !isDeleted, let mediaKind = PreviewMediaKind.classify(path: selected) {
                if mediaKind == .video, case .video = filePreview { return }
                releaseVideoPreview()
                // A cached image is only an immediate first frame. The file may have changed
                // while another path was selected, so always re-read before accepting it as current.
                let keepsCachedPreview: Bool
                switch (mediaKind, filePreview) {
                case (.image, .image), (.pdf, .pdf):
                    keepsCachedPreview = true
                default:
                    keepsCachedPreview = false
                }
                if !keepsCachedPreview { documentSession.setPreview(.loading(mediaKind)) }
                let preview = try await traceWorkspaceStage("selectedMediaLoad") {
                    try await fileLoadSession.loadMedia(
                        mediaKind, root: root, path: selected, expectedRootIdentity: rootIdentity)
                }
                guard documentSession.publicationIntent == intent,
                    documentSession.currentRefreshGeneration == generation
                else {
                    if case .video(let playback) = preview { playback.close() }
                    return
                }
                switch preview {
                case .image(let image):
                    documentSession.setPreview(.image(image))
                    previews.insertImage(
                        image, workspace: previewWorkspace, path: selected, generation: cacheGeneration)
                case .pdf(let document):
                    documentSession.setPreview(.pdf(document))
                    previews.insertPDF(
                        document, workspace: previewWorkspace, path: selected, generation: cacheGeneration)
                case .video(let playback):
                    documentSession.setPreview(.video(playback))
                }
                documentSession.setPresentation(nil)
                error = nil
                documentSession.setStale(false)
                return
            }
            releaseVideoPreview()
            documentSession.setPreview(.none)
            let snapshot = try await traceWorkspaceStage("selectedDocumentRead") {
                try await fileLoadSession.readText(
                    root: root, path: selected, allowMissing: isDeleted, expectedRootIdentity: rootIdentity)
            }
            guard documentSession.publicationIntent == intent,
                documentSession.currentRefreshGeneration == generation,
                !comparison || comparisonValidation == validation
            else { return }
            documentSession.setStale(false)
            if comparison {
                try snapshot.content.validateComparisonLineEndings()
                if let revision = baseline?.revision, revision == changesRevision,
                    let accepted = documentSession.acceptedPublication,
                    accepted.contentVersion == snapshot.version,
                    accepted.refinement > 0 || diffRefinement?.stamp == accepted
                {
                    try await workspace.validateComparison(in: root, path: selected)
                    guard documentSession.publicationIntent == intent,
                        documentSession.currentRefreshGeneration == generation,
                        comparisonValidation == validation
                    else { return }
                    error = nil
                    confirmComparison(
                        path: selected, head: revision, content: snapshot.version, generation: generation)
                    publishValidatedRefinement(path: selected, cacheGeneration: cacheGeneration)
                    if isPreparingSideBySide, !sideBySideSession.isRunning {
                        prepareSideBySideProjection()
                    }
                    return
                }
                cancelRefinement()
                let baselineLoad = try await traceWorkspaceStage("comparisonBaselineLoad") {
                    try await comparisonSession.loadBaseline(
                        root: root, path: selected, workingText: snapshot.text,
                        changesRevision: changesRevision, openedWorkspace: previewWorkspace,
                        cacheGeneration: cacheGeneration,
                        isCurrent: {
                            !Task.isCancelled
                                && documentSession.publicationIntent == intent
                                && documentSession.currentRefreshGeneration == generation
                                && comparisonValidation == validation
                        })
                }
                let base = baselineLoad.snapshot
                let baselineLease = baselineLoad.lease
                if let changesRevision, let revision = base.revision, changesRevision != revision {
                    // The active repository scan owns publication of its revision. Replacing it
                    // here would restart the same validation on each explicit Diff retry.
                    if !listingSession.isRunning || (!visible && listingSession.pendingIsNonImmediate == true)
                    {
                        refreshFiles(immediate: true)
                    }
                    return
                }
                let stamp = PresentationStamp(intent: intent, contentVersion: snapshot.version)
                if let accepted = documentSession.acceptedPublication, accepted.intent == intent,
                    accepted.contentVersion == snapshot.version, accepted.refinement > 0,
                    baseline?.revision == base.revision
                {
                    error = nil
                    confirmComparison(
                        path: selected, head: base.revision, content: snapshot.version, generation: generation
                    )
                    if isPreparingSideBySide { prepareSideBySideProjection() }
                    return
                }
                func comparisonCanContinue() -> Bool {
                    guard !Task.isCancelled, documentSession.publicationIntent == intent,
                        comparisonValidation == validation,
                        projectEpoch == epoch, changesError == nil
                    else { return false }
                    if let changesRevision, let revision = base.revision, changesRevision != revision {
                        return false
                    }
                    return documentSession.currentRefreshGeneration == generation
                        || (selectedRefreshSession.isPending && monitoringAvailable && base.revision != nil
                            && base.revision == changesRevision)
                }
                let result = try await traceWorkspaceStage("comparisonDiff") {
                    try await comparisonSession.compare(
                        before: base.text, after: snapshot.text, retaining: baselineLease,
                        isCurrent: { comparisonCanContinue() })
                }
                guard comparisonCanContinue() else { return }
                let projectionCost =
                    8 * 1_024 * 1_024 + (snapshot.byteCount + base.text.utf8.count) * 4
                    + result.lines.count * 192
                let expandedContext = expandsContext
                let initialProjection = try await traceWorkspaceStage("comparisonProjection") {
                    try await projectionWork.run(bytes: projectionCost) {
                        try TextLimits.validatePresentationRows(result.lines.lazy.map(\.text))
                        return try UnifiedProjection.cancellable(result: result, expanded: expandedContext)
                    }
                }
                guard comparisonCanContinue() else { return }
                try await validateWorkspaceRootIdentity(root, epoch: epoch)
                guard comparisonCanContinue() else { return }
                if documentSession.currentRefreshGeneration != generation {
                    // A worktree event can supersede the request while its inputs remain valid.
                    // Check the actual HEAD and attributes before displaying those older inputs.
                    guard let revision = base.revision,
                        try await workspace.validateComparisonRevision(
                            in: root, path: selected, revision: revision),
                        comparisonCanContinue()
                    else { return }
                    try await validateWorkspaceRootIdentity(root, epoch: epoch)
                    guard comparisonCanContinue() else { return }
                }
                let isCurrent = documentSession.currentRefreshGeneration == generation
                error = nil
                if documentSession.acceptPublication(stamp) {
                    comparisonSession.selectBaseline(revision: base.revision)
                    documentSession.setPresentation(
                        CodePresentation(result: result, unified: initialProjection))
                    isPreparingSideBySide = sideBySideEnabled
                    baselineLabel = base.label
                } else if documentSession.acceptedPublication != stamp || !isCurrent {
                    return
                }
                guard isCurrent else { return }
                confirmComparison(
                    path: selected, head: base.revision, content: snapshot.version, generation: generation)
                cachePresentation(path: selected, version: snapshot.version, generation: cacheGeneration)
                scheduleDiffRefinement(
                    snapshot: snapshot, result: result, initial: initialProjection, baseline: base,
                    baselineLease: baselineLease,
                    path: selected,
                    stamp: stamp, cacheGeneration: cacheGeneration)
            } else {
                let stamp = PresentationStamp(intent: intent, contentVersion: snapshot.version)
                error = nil
                if let cached = previews.refinedReading(
                    workspace: previewWorkspace, path: selected, snapshot: snapshot)
                {
                    if documentSession.acceptPublication(
                        .init(intent: intent, contentVersion: snapshot.version, refinement: 1)),
                        presentation?.id != cached.id
                    {
                        documentSession.setPresentation(cached)
                    }
                    return
                }
                if documentSession.acceptPublication(stamp) {
                    documentSession.setPresentation(CodePresentation(reading: snapshot))
                    cachePresentation(path: selected, version: snapshot.version, generation: cacheGeneration)
                    error = nil
                } else if documentSession.acceptedPublication != stamp {
                    return
                }
                scheduleReadingRefinement(
                    snapshot: snapshot, path: selected,
                    intent: intent, generation: generation, cacheGeneration: cacheGeneration)
            }
        } catch is CancellationError {
            return
        } catch {
            guard documentSession.publicationIntent == intent,
                documentSession.currentRefreshGeneration == generation,
                !comparison || comparisonValidation == validation
            else { return }
            if Self.isWorkspaceRootReplacement(error) {
                invalidateWorkspaceAfterRootReplacement(root)
                return
            }
            if let failure = error as? WorkspaceFailure,
                case .workspaceRootTemporarilyUnavailable = failure
            {
                noteWorkspaceRootTemporarilyUnavailable()
            }
            if comparison { repositoryChangesSession.removeReview(for: selected) }
            let keepsLastReadablePresentation =
                !comparison && presentation != nil && PreviewMediaKind.classify(path: selected) == nil
            documentSession.resetPublication()
            cancelRefinement()
            comparisonSession.clearBaseline()
            if !keepsLastReadablePresentation { documentSession.setPresentation(nil) }
            documentSession.setStale(keepsLastReadablePresentation)
            releaseVideoPreview()
            isPreparingSideBySide = false
            previews.remove(workspace: previewWorkspace, path: selected, comparison: comparison)
            self.error = error.localizedDescription
            if let mediaKind = PreviewMediaKind.classify(path: selected) {
                documentSession.setPreview(.unavailable(mediaKind, error.localizedDescription))
            } else {
                documentSession.setPreview(.none)
            }
        }
    }

    private func confirmComparison(path: String, head: String?, content: UInt64, generation: UUID) {
        comparisonSession.confirm(generation: generation)
        repositoryChangesSession.reconcileReview(path: path, head: head, content: content)
    }

    private func releaseVideoPreview() {
        guard case .video(let playback) = filePreview else { return }
        documentSession.setPreview(.none)
        playback.close()
    }

    private func scheduleReadingRefinement(
        snapshot: TextSnapshot, path: String, intent: UUID, generation: UUID,
        cacheGeneration: PreviewCacheGeneration
    ) {
        refinementWorker?.cancel()
        let syntax = syntax
        refinementWorker = Task { [weak self] in
            let spans = await syntax.highlightsWithStatus(for: snapshot)
            guard let self, !Task.isCancelled, self.documentSession.publicationIntent == intent,
                self.documentSession.currentRefreshGeneration == generation,
                self.documentSession.acceptPublication(
                    PresentationStamp(intent: intent, contentVersion: snapshot.version, refinement: 1))
            else { return }
            self.documentSession.setPresentation(CodePresentation(reading: snapshot, highlights: spans))
            self.cachePresentation(path: path, version: snapshot.version, generation: cacheGeneration)
        }
    }

    private func scheduleDiffRefinement(
        snapshot: TextSnapshot, result: DiffResult, initial: UnifiedProjection,
        baseline: BaselineSnapshot, baselineLease: BaselineLease, path: String,
        stamp: PresentationStamp, cacheGeneration: PreviewCacheGeneration
    ) {
        cancelRefinement()
        diffRefinement = DiffRefinement(stamp: stamp)
        let syntax = syntax
        let projectionWork = projectionWork
        refinementWorker = Task { [weak self] in
            defer { withExtendedLifetime(baselineLease) {} }
            let before = baseline.text
            let oldSpans = await syntax.transientHighlightsWithStatus(
                for: TextSnapshot(url: snapshot.url, version: snapshot.version, content: baseline.content))
            guard !Task.isCancelled, self?.documentSession.acceptedPublication == stamp
            else { return }
            let newSpans = await syntax.highlightsWithStatus(for: snapshot)
            guard !Task.isCancelled, self?.documentSession.acceptedPublication == stamp,
                let expanded = self?.expandsContext
            else { return }
            let sourceSyntax = ComparisonSyntax(
                before: oldSpans, after: newSpans, inputBytes: snapshot.byteCount + before.utf8.count)
            let projection: UnifiedProjection
            let projectionLimited: Bool
            let cost =
                8 * 1_024 * 1_024 + sourceSyntax.inputBytes * 4
                + result.lines.count * 192 + sourceSyntax.estimatedSpanBytes
            do {
                projection = try await projectionWork.run(bytes: cost) {
                    let spans = try DiffSyntaxProjection.cancellableSpans(
                        result: result, before: oldSpans.spans, after: newSpans.spans)
                    return try UnifiedProjection.cancellable(
                        result: result, syntax: spans, expanded: expanded)
                }
                projectionLimited = false
            } catch is CancellationError {
                return
            } catch {
                projection = initial
                projectionLimited = true
            }
            guard let self, !Task.isCancelled, self.documentSession.acceptedPublication == stamp,
                self.diffRefinement?.stamp == stamp
            else { return }
            let refined = CodePresentation(
                result: result, unified: projection, comparisonSyntax: sourceSyntax,
                projectionLimited: projectionLimited)
            self.diffRefinement?.completed = (refined, projectionLimited)
            self.publishValidatedRefinement(path: path, cacheGeneration: cacheGeneration)
        }
    }

    // A repository notification revokes permission to review immediately. Syntax work belongs
    // to the immutable Diff it decorates and may finish while those inputs are being revalidated.
    private func publishValidatedRefinement(path: String, cacheGeneration: PreviewCacheGeneration) {
        guard !isRefreshingFiles, let refinement = diffRefinement, let result = refinement.completed,
            documentSession.acceptedPublication == refinement.stamp,
            confirmedComparisonGeneration == documentSession.currentRefreshGeneration
        else { return }
        diffRefinement = nil
        let stamp = refinement.stamp
        if !result.limited {
            guard
                documentSession.acceptPublication(
                    .init(intent: stamp.intent, contentVersion: stamp.contentVersion, refinement: 1))
            else { return }
        }
        sideBySideSession.cancel()
        documentSession.setPresentation(result.presentation)
        isPreparingSideBySide = sideBySideEnabled
        cachePresentation(path: path, version: stamp.contentVersion, generation: cacheGeneration)
        if sideBySideEnabled { prepareSideBySideProjection() }
    }

    private func cachePresentation(
        path: String, version: UInt64, generation: PreviewCacheGeneration
    ) {
        guard let presentation, let previewWorkspace else { return }
        let revision = showsDiff ? baseline?.revision : nil
        guard !showsDiff || revision != nil else { return }
        previews.insert(
            presentation, workspace: previewWorkspace, path: path, comparison: showsDiff,
            comparisonRevision: revision, expanded: showsDiff && expandsContext,
            sideBySide: showsDiff && presentation.sideBySide != nil, version: version,
            refinement: documentSession.acceptedPublication?.refinement ?? 0, generation: generation)
    }

    private func cachedPresentation(path: String) -> CodePresentation? {
        guard let previewWorkspace, !showsDiff || (changesError == nil && changesRevision != nil)
        else { return nil }
        return previews.value(
            workspace: previewWorkspace, path: path, comparison: showsDiff,
            comparisonRevision: showsDiff ? changesRevision : nil, expanded: showsDiff && expandsContext,
            sideBySide: showsDiff && sideBySideEnabled)
    }

    private func bindPreviewWorkspace(_ next: OpenedWorkspaceRoot?) {
        guard previewWorkspace != next else { return }
        if let previewWorkspace { previews.release(workspace: previewWorkspace) }
        previewWorkspace = next
        if let next { previews.acquire(workspace: next) }
    }

    public var hunkCount: Int { presentation?.hunkStarts.count ?? 0 }
    public var isInitialComparison: Bool { baseline?.revision?.hasPrefix("unborn:") == true }
    public func navigateHunk(_ delta: Int) {
        if staging.active {
            staging.navigate(delta)
            return
        }
        guard let starts = presentation?.hunkStarts else { return }
        guard !starts.isEmpty else { return }
        documentSession.setHunkCursor((hunkCursor + delta % starts.count + starts.count) % starts.count)
        documentSession.setNavigation(CodeNavigation(line: starts[hunkCursor]))
    }

    public func navigateToLine(_ line: Int) {
        documentSession.setNavigation(CodeNavigation(line: line))
    }

    public var canReview: Bool {
        !focusesSideEditor && !graphVisible(side: false) && !showingHistoricalPatch && !staging.active
            && showsDiff
            && displayReadyForReview
            && monitoringAvailable && !isUpdating
            && !selectedRefreshSession.isPending
            && !listingSession.hasPendingWork
            && error == nil
            && !isRefreshingFiles && changesError == nil
            && confirmedComparisonGeneration == documentSession.currentRefreshGeneration
            && baseline?.revision == changesRevision
            && presentation?.diff?.isCoarse == false
            && changedFiles.contains {
                selected?.utf8.elementsEqual($0.path.utf8) == true && $0.changeKind != .conflicted
                    && !$0.hasModeChange
                    && !$0.hasUnsupportedGitType
            }
    }
    public func markReviewed() {
        guard canReview, let selected, let head = changesRevision,
            let content = documentSession.acceptedPublication?.contentVersion
        else { return }
        repositoryChangesSession.markReviewed(path: selected, head: head, content: content)
    }

    public func toggleContext() {
        expandsContext.toggle()
        documentSession.resetPublication()
        refresh()
    }

    public func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        staging.setVisible(value)
        if value {
            guard root != nil, !openSession.isOpening else { return }
            if !monitoringAvailable {
                reload()
            } else {
                startListingRefreshIfNeeded()
                startSelectedRefreshIfNeeded(immediate: true)
                if !listingSession.isRunning { refreshOpenHistoriesIfNeeded() }
            }
            return
        }

        guard let selected, let mediaKind = PreviewMediaKind.classify(path: selected) else { return }

        // Invalidate any media open that is suspended across an async boundary. If it finishes
        // later, updateSelected closes the returned playback instead of retaining it offscreen.
        documentSession.invalidateRefresh()
        selectedRefreshSession.enqueue(immediate: false)
        supersedeWorker()
        switch mediaKind {
        case .image, .pdf:
            documentSession.setPreview(.none)
        case .video:
            releaseVideoPreview()
        }
    }

    public func refreshFiles(immediate: Bool = false) {
        enqueueListingRefresh(immediate: immediate, initialListing: nil)
    }

    private func bindRepositoryFiles(_ files: [URL]) {
        observationSession.bindRepositoryFiles(
            files, onChange: { [weak self] change in self?.workspaceChanged(change) },
            onStatusChange: { [weak self] in self?.updateMonitoringStatus() })
        updateMonitoringStatus()
    }

    private func bindStableRepositoryFiles(in root: URL, epoch: UUID, generation: UUID) async throws -> Bool {
        var files = try await workspace.repositoryObservationFiles(in: root)
        for _ in 0..<4 {
            guard projectEpoch == epoch, listingSession.generation == generation else { return false }
            bindRepositoryFiles(files)
            await observationSession.waitForRepositoryFiles(files)
            guard projectEpoch == epoch, listingSession.generation == generation else { return false }
            // Revalidation must start after the watchers exist; joining an older in-flight scan
            // would leave changes between discovery and subscription unobserved.
            let current = try await workspace.revalidateRepositoryObservationFiles(in: root)
            guard projectEpoch == epoch, listingSession.generation == generation else { return false }
            if Set(current) == Set(files) { return true }
            files = current
        }
        throw WorkspaceFailure.unavailable("Git configuration changed during the scan. Reload to retry.")
    }

    // Compare the immutable snapshots in the listing worker before returning to MainActor.
    // HEAD can stay fixed while the set of working-tree changes is replaced.
    private nonisolated func scanChanges(in root: URL, previous: FileListing?) async throws
        -> (listing: FileListing, filesChanged: Bool)
    {
        let listing = try await workspace.changes(in: root)
        try Task.checkCancellation()
        guard !listing.isLimited, listing !== previous else { return (listing, false) }
        return (listing, try !listing.containsSameFiles(as: previous?.files ?? []))
    }

    private func clearChangedFiles() {
        repositoryChangesSession.invalidateSnapshot()
    }

    private func publishFileTree(_ snapshot: FileTreeSnapshot) {
        let treeChanged = fileTreeSession.publish(snapshot)
        if treeChanged {
            files = snapshot.listing.files
            fileTree = snapshot.nodes
            fileTreeRevision = fileTreeSession.revision
        }
    }

    private static func affectsNestedProject(_ change: WorkspaceChange, project: URL, ancestor: URL) -> Bool {
        let paths: [URL]
        switch change {
        case .rescan: return true
        case .fileContents(let changed), .fileStructure(let changed): paths = changed
        }
        return paths.contains { url in
            let path = url.standardizedFileURL
            let gitDirectory = ancestor.appendingPathComponent(".git").path
            if path.path == gitDirectory || path.path.hasPrefix(gitDirectory + "/") { return true }
            let parent = path.deletingLastPathComponent().path
            return project.path.hasPrefix(parent + "/")
                && [".gitattributes", ".gitignore", ".gitmodules", ".git"].contains(path.lastPathComponent)
        }
    }

    private func workspaceChanged(_ change: WorkspaceChange) {
        guard let root else { return }
        let paths: [URL]
        let structural: Bool
        switch change {
        case .rescan:
            invalidateRepositoryState()
            if openSession.isOpening(epoch: projectEpoch) {
                openSession.noteStructuralChange(during: projectEpoch)
                listingSession.invalidateGeneration()
            } else {
                enqueueListingRefresh(immediate: false, initialListing: nil, supersedeActive: true)
            }
            return
        case .fileContents(let urls):
            paths = urls
            structural = false
        case .fileStructure(let urls):
            paths = urls
            structural = true
        }
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var full = structural || completeListing == nil || fileListingWarning != nil || changesError != nil
        var policy = paths.isEmpty
        for url in paths {
            let path = url.standardizedFileURL.path
            guard path.utf8.starts(with: prefix.utf8) else {
                policy = true
                break
            }
            let relative = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
            if Self.isRepositoryPolicyPath(relative) {
                policy = true
                break
            }
            repositoryChangesSession.requireReviewValidation(for: relative)
            if fileTreeSession.snapshot?.completePaths?.contains(relative) != true { full = true }
        }
        if policy { invalidateRepositoryState() }
        if openSession.isOpening(epoch: projectEpoch) {
            if structural || policy {
                openSession.noteStructuralChange(during: projectEpoch)
                listingSession.invalidateGeneration()
            } else {
                openSession.noteContentChange(during: projectEpoch)
            }
            return
        }
        enqueueListingRefresh(immediate: false, initialListing: nil, full: full || policy)
    }

    private func shouldRestartInitialListing(after epoch: UUID) -> Bool {
        openSession.shouldRestartInitialListing(
            for: projectEpoch, after: epoch, currentGeneration: listingSession.generation)
    }

    private func invalidateRepositoryState() {
        repositoryChangesSession.invalidateReviews()
        if let previewWorkspace { previews.fileHistories.remove(workspace: previewWorkspace) }
        historyRefreshRequested = isFileHistoryPresented || isGitLogPresented
        if isFileHistoryPresented { resetFileHistory() }
        if isGitLogPresented { resetRepositoryHistory() }
    }

    private func refreshOpenHistoriesIfNeeded() {
        guard visible, historyRefreshRequested, let root else { return }
        historyRefreshRequested = false
        if isFileHistoryPresented, let selected {
            refreshHistory(in: root, path: selected, allowCache: false)
        }
        if isGitLogPresented { loadRepositoryHistory(reset: true) }
    }

    private static func isRepositoryPolicyPath(_ path: String) -> Bool {
        path.unicodeScalars.split(separator: "/").contains {
            switch String($0) {
            case ".git", ".gitignore", ".gitattributes", ".gitmodules": true
            default: false
            }
        }
    }

    private func enqueueListingRefresh(
        immediate: Bool, initialListing: FileListing?, full: Bool = true, supersedeActive: Bool = false
    ) {
        guard let root else { return }
        let contentOnly = !full && !immediate && initialListing == nil
        // An active scan is allowed to publish its bounded snapshot while this request remains
        // queued as the next refresh. Invalidating its generation on every FSEvents batch makes
        // sustained writes restart the same scan indefinitely. `isRefreshingFiles` keeps review
        // actions disabled until the queued refresh also completes.
        listingSession.enqueue(
            immediate: immediate, initialListing: initialListing, full: full,
            supersedeActive: supersedeActive)
        if showsDiff && !contentOnly && initialListing == nil {
            invalidateComparisonWork()
        }
        if initialListing == nil {
            workspace.invalidateRepositoryScans(in: root)
            staging.invalidate()
        }
        updateMonitoringStatus()
        isRefreshingFiles = true
        startListingRefreshIfNeeded()
    }

    private func startListingRefreshIfNeeded() {
        guard let root, listingSession.hasPendingWork else { return }
        let epoch = projectEpoch
        listingSession.startWorker(
            isVisible: { [weak self] in self?.visible == true },
            run: { [weak self] workerID in
                guard let self else { return }
                while let work = await self.listingSession.nextRequest(
                    workerID: workerID,
                    epochIsCurrent: { self.projectEpoch == epoch },
                    isVisible: { self.visible })
                {
                    let request = work.request
                    if self.hasVisibleComparisonTab { self.comparisonTabRevision = UUID() }
                    self.staging.refresh(explicit: request.immediate)
                    let userRequested = request.immediate
                    let initialListing = request.initialListing
                    let fullListing = request.full
                    defer { self.listingSession.finishRequest(workerID: workerID) }
                    let generation = work.generation
                    do {
                        let listing: FileListing
                        let publishedListing = initialListing ?? (fullListing ? nil : self.completeListing)
                        if let publishedListing {
                            listing = publishedListing
                        } else {
                            listing = try await self.traceWorkspaceStage("refreshFileListing") {
                                try await self.workspace.files(in: root)
                            }
                        }
                        guard self.projectEpoch == epoch, self.listingSession.generation == generation else {
                            continue
                        }
                        try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                        if listing.usesGitIgnore && initialListing == nil && fullListing {
                            guard
                                try await self.bindStableRepositoryFiles(
                                    in: root, epoch: epoch, generation: generation)
                            else { continue }
                        }
                        let branch =
                            initialListing != nil || !fullListing
                            ? self.branchLabel
                            : (listing.usesGitIgnore
                                ? try await self.traceWorkspaceStage("refreshBranchLookup") {
                                    try await self.workspace.branch(in: root)
                                } : L10n.text("Local folder"))
                        guard self.projectEpoch == epoch, self.listingSession.generation == generation else {
                            continue
                        }
                        try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                        let fileIndex: FileTreeSnapshot?
                        if publishedListing == nil {
                            fileIndex = try await self.traceWorkspaceStage("refreshFileTreeProjection") {
                                try await self.navigationIndices.snapshot(
                                    for: listing, previous: self.fileTreeSession.snapshot)
                            }
                        } else {
                            fileIndex = nil
                        }
                        guard self.projectEpoch == epoch, self.listingSession.generation == generation else {
                            continue
                        }
                        try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                        guard self.projectEpoch == epoch, self.listingSession.generation == generation else {
                            continue
                        }
                        self.branchLabel = branch
                        self.repositorySupportsChanges = listing.usesGitIgnore
                        if let fileIndex { self.publishFileTree(fileIndex) }
                        if self.showsDiff || listing.usesGitIgnore {
                            do {
                                let (changes, changedListing) = try await self.traceWorkspaceStage(
                                    "refreshChangesScan"
                                ) {
                                    try await self.scanChanges(in: root, previous: self.publishedChanges)
                                }
                                guard self.projectEpoch == epoch, self.listingSession.generation == generation
                                else {
                                    continue
                                }
                                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                                guard self.projectEpoch == epoch, self.listingSession.generation == generation
                                else {
                                    continue
                                }
                                if changes.isLimited {
                                    self.repositoryChangesSession.setError(
                                        L10n.text("The changed-file listing is incomplete."))
                                    self.invalidateChanges(in: root)
                                    if initialListing == nil || self.showsDiff {
                                        self.refresh(immediate: userRequested)
                                    }
                                    self.fileListingWarning = self.warning(for: listing)
                                    continue
                                }
                                if self.isFileHistoryPresented, !self.historyRefreshRequested,
                                    let previous = self.changesRevision, previous != changes.revision,
                                    let path = self.selected
                                {
                                    self.resetFileHistory()
                                    self.refreshHistory(in: root, path: path, allowCache: false)
                                }
                                let revisionChanged = self.changesRevision != changes.revision
                                if (self.changesRevision != nil && revisionChanged && self.showsDiff)
                                    || (self.baseline != nil && self.baseline?.revision != changes.revision)
                                {
                                    self.invalidateComparisonWork()
                                    self.cancelRefinement()
                                    self.documentSession.resetPublication()
                                    self.comparisonSession.clearBaseline()
                                    self.documentSession.setPresentation(nil)
                                    self.documentSession.setStale(false)
                                    self.repositoryChangesSession.invalidateReviews()
                                }
                                // The page token includes refs and filters. Changes only supplies HEAD.
                                let previousHead = self.repositoryHistoryHead ?? self.changesRevision
                                self.repositoryChangesSession.publish(changes, filesChanged: changedListing)
                                if self.isGitLogPresented, !self.historyRefreshRequested,
                                    (previousHead != nil && previousHead != changes.revision)
                                        || self.repositoryHistoryError != nil
                                {
                                    self.loadRepositoryHistory(reset: true)
                                }
                            } catch {
                                guard self.listingSession.isCurrentWorker(workerID),
                                    self.projectEpoch == epoch, self.listingSession.generation == generation
                                else { continue }
                                if let failure = error as? WorkspaceFailure,
                                    case .workspaceRootTemporarilyUnavailable = failure
                                {
                                    self.noteWorkspaceRootTemporarilyUnavailable()
                                }
                                if let failure = error as? WorkspaceFailure,
                                    Self.isWorkspaceRootReplacement(failure)
                                {
                                    throw failure
                                }
                                if self.projectEpoch == epoch && self.listingSession.generation == generation
                                {
                                    self.repositoryChangesSession.setError(error.localizedDescription)
                                    self.invalidateChanges(in: root)
                                }
                            }
                        } else {
                            self.clearChangedFiles()
                            self.repositoryChangesSession.setError(nil)
                        }
                        guard self.projectEpoch == epoch, self.listingSession.generation == generation else {
                            continue
                        }
                        if initialListing == nil || self.showsDiff {
                            self.enqueueSelectedRefresh(
                                immediate: userRequested,
                                reason: request.contentOnly ? .repositoryContents : .validate)
                        }
                        self.fileListingWarning = self.warning(for: listing)
                    } catch is CancellationError { break } catch {
                        guard self.listingSession.isCurrentWorker(workerID),
                            self.projectEpoch == epoch, self.listingSession.generation == generation
                        else { continue }
                        if let failure = error as? WorkspaceFailure,
                            case .workspaceRootTemporarilyUnavailable = failure
                        {
                            self.noteWorkspaceRootTemporarilyUnavailable()
                        }
                        if self.projectEpoch == epoch && self.listingSession.generation == generation {
                            if let failure = error as? WorkspaceFailure,
                                Self.isWorkspaceRootReplacement(failure)
                            {
                                self.invalidateWorkspaceAfterRootReplacement(root)
                            } else {
                                self.error = error.localizedDescription
                                if self.showsDiff || self.repositorySupportsChanges {
                                    self.repositoryChangesSession.setError(error.localizedDescription)
                                    self.invalidateChanges(in: root)
                                }
                            }
                        }
                    }
                }
            },
            onFinish: { [weak self] in
                guard let self else { return }
                self.isRefreshingFiles = self.listingSession.hasPendingWork
                if !self.isRefreshingFiles { self.refreshOpenHistoriesIfNeeded() }
            })
    }

    private func cancelListingRefresh() {
        listingSession.cancel()
        isRefreshingFiles = false
    }

    private func invalidateComparison(in root: URL) {
        clearChangedFiles()
        documentSession.resetPublication()
        invalidateComparisonWork()
        cancelRefinement()
        comparisonSession.clearBaseline()
        documentSession.setPresentation(nil)
        documentSession.setStale(false)
        if let path = selected, let previewWorkspace {
            previews.remove(workspace: previewWorkspace, path: path, comparison: true)
        }
    }

    private func invalidateChanges(in root: URL) {
        if showsDiff {
            invalidateComparison(in: root)
        } else {
            clearChangedFiles()
        }
    }

    private static func isWorkspaceRootReplacement(_ failure: WorkspaceFailure) -> Bool {
        switch failure {
        case .workspaceRootChanged, .workspaceRootChangedWhileOpening: true
        default: false
        }
    }

    private static func isWorkspaceRootReplacement(_ error: Error) -> Bool {
        guard let failure = error as? WorkspaceFailure else { return false }
        return isWorkspaceRootReplacement(failure)
    }

    private func invalidateWorkspaceAfterRootReplacement(_ root: URL) {
        if let previewWorkspace { previews.invalidate(workspace: previewWorkspace) }
        endWorkspaceSession()
        rootSession.request(root)
        let message = WorkspaceFailure.workspaceRootChanged.localizedDescription
        repositoryChangesSession.setError(message)
        error = message
    }

    public func reload() {
        if case .requested(let url) = rootState {
            guard !openSession.isOpening else { return }
            let epoch = projectEpoch
            Task {
                guard projectEpoch == epoch else { return }
                await open(url)
            }
            return
        }
        guard root != nil else { return }
        supersedeWorker()
        invalidateRepositoryState()
        refreshFiles(immediate: true)
        documentSession.resetPublication()
        comparisonSession.clearBaseline()
        refresh(immediate: true, selectedFileChanged: true)
    }
    public func close() { endWorkspaceSession() }

    private func endWorkspaceSession() {
        editorDrag.clear()
        graphOnSide = false
        sideLeads = false
        tabs = EditorTabs()
        sideTabs = EditorTabs()
        focusesSideEditor = false
        inspectedGraphCommit = nil
        displayedColumns.removeAll()
        staging.close()
        openSession.cancel()
        monitoringRetry?.cancel()
        monitoringRetry = nil
        sideBySideSession.cancel()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        comparisonSession.invalidate()
        cancelRefinement()
        rootSession.close()
        branchLabel = L10n.text("Local folder")
        error = nil
        repositoryChangesSession.invalidateReviews()
        releaseVideoPreview()
        documentSession.close()
        isUpdating = false
        comparisonSession.clearBaseline()
        files = []
        clearChangedFiles()
        repositoryChangesSession.setError(nil)
        setGitLogPresented(false)
        repositoryHistorySession.setFilter(RepositoryHistoryFilter())
        repositorySupportsChanges = false
        fileTree = .empty
        fileTreeSession.clear()
        fileTreeRevision = fileTreeSession.revision
        fileListingWarning = nil
        bindPreviewWorkspace(nil)
        observationSession.cancelAll()
        setFileHistoryPresented(false)
        resetFileHistory()
        historyRefreshRequested = false
        cancelListingRefresh()
        selectedRefreshSession.clearPending()
        supersedeWorker()
        monitoringAvailable = false
    }
}
