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
    @Published public internal(set) var changedFiles: [ProjectFile] = []
    var changedFilesRevision = UUID()
    var publishedChanges: FileListing? { repositoryChangesSession.listing }
    var quickOpenListing: FileListing? {
        if staging.active { return staging.rows.searchableFiles }
        return showsDiff ? repositoryChangesSession.listing : fileTreeSession.listing
    }
    var quickOpenRevision: UUID {
        if staging.active { return staging.rows.searchableFiles.id }
        return showsDiff ? changedFilesRevision : fileTreeRevision
    }
    @Published public internal(set) var changesError: String?
    @Published public internal(set) var changesWarning: String?
    let repositoryChangesSession: RepositoryChangesSession
    private var repositoryChangesObservation: AnyCancellable?
    @Published public internal(set) var history: [FileCommit] = []
    @Published public internal(set) var historyError: String?
    let fileHistorySession: FileHistorySession
    private var fileHistoryObservation: AnyCancellable?
    let primaryPane = EditorPaneSession()
    let companionPane = EditorPaneSession()
    @Published var tabs = EditorTabs()
    @Published var sideTabs = EditorTabs()
    @Published var focusesSideEditor = false
    @Published var graphOnSide = false
    @Published var sideLeads = false
    let editorDrag = EditorDragSession()
    var hasSideGroup: Bool { sideTabs.active != nil || (graphOnSide && historyTab != .closed) }
    func graphVisible(side: Bool) -> Bool { isGitLogPresented && graphOnSide == side }
    @Published var comparisonTabRevision = UUID()
    @Published var inspectedGraphCommit: FileCommit?
    var inspectedParent: String?
    let fileObserver: any FileObserving
    enum HistoryTab { case closed, background, active }
    @Published var historyTab: HistoryTab = .closed
    public var isGitLogPresented: Bool { historyTab == .active }
    let repositoryHistorySession: RepositoryHistorySession
    var graphLayout: CommitGraphLayout { repositoryHistorySession.graphLayout }
    @Published public internal(set) var repositoryHistory: [FileCommit] = []
    @Published public internal(set) var repositoryHistoryError: String?
    @Published public internal(set) var repositoryHistoryIsLoading = false
    @Published public internal(set) var repositoryHistoryHasMore = false
    @Published public internal(set) var repositoryHistoryLimitReached = false
    @Published var repositoryHistoryHeadReference: String?
    @Published var repositoryReferences: [RepositoryReference] = []
    @Published var repositoryReferencesAreLimited = false
    @Published var repositoryHistoryFilter = RepositoryHistoryFilter()
    var repositoryHistoryHead: String? { repositoryHistorySession.headCommit }
    private var repositoryHistoryObservation: AnyCancellable?
    var isFileHistoryPresented = false
    var historyRefreshRequested = false
    @Published var fileTree: FileTreeNode.Children = .empty
    @Published var fileTreeRevision = UUID()
    @Published public internal(set) var branchLabel = "Local folder"
    let rootSession = WorkspaceRootSession()
    private var rootSessionObservation: AnyCancellable?
    var rootState: WorkspaceRootSession.State { rootSession.state }
    public var root: URL? { rootSession.root }
    var displayedRoot: URL? { rootSession.displayedRoot }
    var folderOpenError: String? {
        guard case .requested = rootState else { return nil }
        return error
    }
    var rootIdentity: WorkspaceRootIdentity? { rootSession.rootIdentity }
    @Published public internal(set) var files: [ProjectFile] = []
    let documentSession = WorkspaceDocumentSession()
    private var documentSessionObservations = Set<AnyCancellable>()
    @Published public internal(set) var selected: String?
    @Published public internal(set) var presentation: CodePresentation?
    @Published public internal(set) var isPresentationStale = false
    @Published public internal(set) var filePreview: FilePreviewState = .none
    @Published public internal(set) var error: String?
    @Published public internal(set) var isUpdating = false
    @Published public internal(set) var isRefreshingFiles = false
    @Published public internal(set) var monitoringAvailable = false
    @Published public internal(set) var repositorySupportsChanges = false
    public var changesIndicator: ChangesIndicator {
        guard root != nil, repositorySupportsChanges || showsDiff else { return .hidden }
        if changesError != nil || showsMonitoringUnavailableWarning { return .unavailable }
        if isRefreshingFiles { return .checking }
        guard changesRevision != nil else { return .unavailable }
        if changesWarning != nil { return .partial(changedFiles.count) }
        return changedFiles.isEmpty ? .clean : .count(changedFiles.count)
    }
    var cleanChangesTitle: String {
        if checkpointSession.activeCheckpoint != nil {
            return L10n.text("No changes since checkpoint")
        }
        if let branchBase = checkpointSession.activeBranchBase {
            return L10n.format("No diff from %@", branchBase.referenceName)
        }
        if changesRevision?.hasPrefix("unborn:") == true { return L10n.text("No files to review yet") }
        return L10n.text("No diff from the last commit")
    }
    /// The last complete nonempty count can stay visible while a newer scan is pending.
    /// It must never outlive an error or stand in for a successfully refreshed result.
    var previousChangesBadgeCount: Int? {
        guard changesRevision != nil, changesError == nil, !showsMonitoringUnavailableWarning,
            !changedFiles.isEmpty
        else { return nil }
        return changedFiles.count
    }
    public var syntaxLimited: Bool { presentation?.syntaxLimited ?? false }
    @Published public internal(set) var fileListingWarning: String?
    @Published public internal(set) var baselineLabel = "HEAD"
    var displayedBaselineLabel: String? {
        if let checkpointScope = checkpointSession.scopeDisplayLabel {
            return checkpointScope
        }
        return baseline == nil ? nil : baselineLabel
    }
    @Published public internal(set) var showsDiff = false
    @Published public internal(set) var navigation: CodeNavigation?
    @Published public internal(set) var hunkCursor = 0
    public var reviewed: Bool {
        selected.map { canReview && repositoryChangesSession.isReviewed($0) } ?? false
    }

    public func isReviewed(_ path: String) -> Bool { repositoryChangesSession.isReviewed(path) }
    public func changeKind(forPath path: String) -> FileChangeKind? {
        repositoryChangesSession.file(atPath: path)?.changeKind
    }
    public var changesTriageCounts: [(category: ChangeTriageCategory, count: Int)] {
        repositoryChangesSession.triageCounts
    }

    public var reviewedChangesCount: Int {
        changedFiles.reduce(0) { $0 + (isReviewed($1.path) ? 1 : 0) }
    }
    @Published public internal(set) var expandsContext = false
    @Published public internal(set) var ignoresWhitespace = false
    public var diffOptions: DiffOptions { DiffOptions(ignoreWhitespace: ignoresWhitespace) }
    public let projectSearchSession: ProjectSearchSession
    public let reviewNotesSession: ReviewNotesSession
    public let checkpointSession: WorkingTreeCheckpointSession
    public let recentProjects: RecentProjectsStore?
    var latestRawGitChanges: FileListing?
    var latestGitHeadRevision: String?
    @Published public internal(set) var worktrees: [RepositoryWorktree] = []
    @Published public internal(set) var isRefreshingWorktrees = false
    @Published public var changesTriageFilter: ChangeTriageCategory? = nil
    private var worktreeTask: Task<Void, Never>?
    private var reviewNotesObservation: AnyCancellable?
    private var checkpointObservation: AnyCancellable?
    @Published public internal(set) var isPreparingSideBySide = false
    @Published public internal(set) var sideBySidePreparationError: String?
    public internal(set) var sideBySideEnabled = false
    var displayedColumns: [CodeDiffSide?: (owner: UUID, presentation: UUID)] = [:]
    var displayedImageComparisonRevision: String?

    func markImageComparisonDisplayed(_ comparison: ImageComparisonPreview) {
        let key =
            "\(comparison.revision ?? "")|\(comparison.before?.sha256Hex ?? "nil")|\(comparison.after?.sha256Hex ?? "nil")"
        guard displayedImageComparisonRevision != key else { return }
        displayedImageComparisonRevision = key
        objectWillChange.send()
    }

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

    var parkedPrimary = false

    var displayReadyForReview: Bool {
        guard visible, !graphVisible(side: false) else { return false }
        if case .imageComparison(let cmp) = filePreview {
            let key =
                "\(cmp.revision ?? "")|\(cmp.before?.sha256Hex ?? "nil")|\(cmp.after?.sha256Hex ?? "nil")"
            return displayedImageComparisonRevision == key
        }
        guard let presentation else { return false }
        guard sideBySideEnabled else { return displayedColumns[nil]?.presentation == presentation.id }
        guard presentation.sideBySide != nil,
            !isPreparingSideBySide, sideBySidePreparationError == nil
        else { return false }
        return displayedColumns[.before]?.presentation == presentation.id
            && displayedColumns[.after]?.presentation == presentation.id
    }

    let sideBySideSession: SideBySideProjectionSession
    let openSession = WorkspaceOpenSession()
    let workspace: any WorkspaceReading
    let editorThemes: EditorThemeSettings
    let syntax: any SyntaxProviding
    let diff: any DiffComputing
    let fileLoadSession: WorkspaceFileLoadSession
    let staging: StagingSession
    private var stagingObservation: AnyCancellable?
    let projectionWork: ProjectionWork
    let navigationIndices: NavigationIndexStore
    let processingAdmission: WorkAdmission
    let editorContentIndexCache: EditorContentIndexCache
    let thumbnailDisplay: ThumbnailDisplayStore
    let outlineProjectionCache: OutlineProjectionCache?
    let observationSession: WorkspaceObservationSession
    var monitoringRetry: Task<Void, Never>?
    let listingSession = WorkspaceListingSession()
    let fileTreeSession = FileTreeSession()
    var completeListing: FileListing? { fileTreeSession.completeListing }
    var visible = true
    let comparisonSession: WorkspaceComparisonSession
    var comparisonValidation: UUID { comparisonSession.validation }
    var confirmedComparisonGeneration: UUID? { comparisonSession.confirmedGeneration }
    var projectEpoch: UUID { rootSession.epoch }
    var refinementWorker: Task<Void, Never>?
    struct DiffRefinement {
        let stamp: PresentationStamp
        var completed: (presentation: CodePresentation, limited: Bool)?
    }
    var diffRefinement: DiffRefinement?
    let selectedRefreshSession = WorkspaceSelectedRefreshSession()
    let previews: PreviewCache
    var previewWorkspace: OpenedWorkspaceRoot?
    var baseline: WorkspaceBaselineSelection? { comparisonSession.baseline }
    var changesRevision: String? { repositoryChangesSession.revision }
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
        editorThemes: EditorThemeSettings? = nil,
        recentProjects: RecentProjectsStore? = nil,
        reviewNotesStore: ReviewNotesStore? = nil
    ) {
        self.recentProjects = recentProjects
        self.reviewNotesSession = ReviewNotesSession(store: reviewNotesStore)
        self.checkpointSession = WorkingTreeCheckpointSession(
            workspace: workspace, retainedBytes: retainedBytes)
        self.projectSearchSession = ProjectSearchSession(searcher: workspace)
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
        self.reviewNotesObservation = reviewNotesSession.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
        self.checkpointObservation = checkpointSession.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
        for pane in [primaryPane, companionPane] {
            pane.didChange.sink { [weak self] in self?.objectWillChange.send() }
                .store(in: &documentSessionObservations)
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
        recentProjects?.record(url)
        reviewNotesSession.bindWorkspace(canonicalPath: url.path)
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
                    : "Local folder"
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
            if listing.usesGitIgnore {
                refreshWorktrees()
            } else {
                worktrees = []
            }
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

    func traceWorkspaceStage<Value>(
        _ name: StaticString, operation: () async throws -> Value
    ) async rethrows -> Value {
        let interval = openSignposter.beginInterval(name)
        defer { openSignposter.endInterval(name, interval) }
        return try await operation()
    }

    func validateWorkspaceRootIdentity(
        _ url: URL, epoch: UUID, failure: WorkspaceFailure = .workspaceRootChanged
    ) async throws {
        guard let expected = rootIdentity else { return }
        let actual = try await workspace.rootIdentity(at: url)
        guard projectEpoch == epoch else { throw CancellationError() }
        guard actual == expected else { throw failure }
    }

    public func select(_ path: String, initialNavigation: CodeNavigation? = nil) {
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
        if let initialNavigation {
            documentSession.setNavigation(initialNavigation)
        }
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
        guard !parkedPrimary else { return }
        observeSelection(in: root, path: path)
        refresh(immediate: true)
    }

    func observeSelection(in root: URL, path: String) {
        let isPolicyPath = Self.isRepositoryPolicyPath(path)
        observationSession.observeSelectedFile(
            root.appendingPathComponent(path),
            onChange: { [weak self] change in
                guard let self, self.selected?.utf8.elementsEqual(path.utf8) == true else { return }
                self.reviewNotesSession.markStale(forPath: path)
                self.enqueueSelectedRefresh(reason: isPolicyPath ? .validate : .file(change))
            },
            onStatusChange: { [weak self] in
                guard let self, self.selected?.utf8.elementsEqual(path.utf8) == true else { return }
                self.updateMonitoringStatus()
            })
        updateMonitoringStatus()
    }

    var showsMonitoringUnavailableWarning: Bool {
        !monitoringAvailable
            && !(observationSession.isRepositoryMonitoringAvailable
                && observationSession.isSelectedFileStarting)
    }

    func updateMonitoringStatus() {
        let repoHealthy = observationSession.isRepositoryMonitoringAvailable
        monitoringAvailable = observationSession.isMonitoringAvailable
        if !repoHealthy {
            repositoryChangesSession.invalidateReviews()
        } else if observationSession.isSelectedFileMonitoringFailed, let selected {
            repositoryChangesSession.removeReview(for: selected)
        }
        if !monitoringAvailable && !observationSession.isSelectedFileStarting && root != nil {
            scheduleMonitoringRetry()
        }
    }

    func noteWorkspaceRootTemporarilyUnavailable() {
        observationSession.noteRootTemporarilyUnavailable()
        monitoringAvailable = observationSession.isMonitoringAvailable
        repositoryChangesSession.invalidateReviews()
        scheduleMonitoringRetry()
    }

    func warning(for listing: FileListing) -> String? {
        if listing.issue == .gitUnavailable { return WorkspaceFailure.gitUnavailable.localizedDescription }
        if listing.issue == .gitListingFailed {
            return L10n.text("Git file listing failed. Showing a limited filesystem listing.")
        }
        return listing.isLimited ? L10n.text("The file listing is incomplete.") : nil
    }

    func scheduleMonitoringRetry() {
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

    public func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        staging.setVisible(value && !parkedPrimary)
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

    public func refreshWorktrees() {
        worktreeTask?.cancel()
        guard let root else {
            worktrees = []
            isRefreshingWorktrees = false
            return
        }
        let reader = workspace
        let epoch = projectEpoch
        isRefreshingWorktrees = true
        worktreeTask = Task { [weak self] in
            do {
                let discovered = try await reader.worktrees(in: root)
                guard let self, !Task.isCancelled, self.projectEpoch == epoch else { return }
                self.worktrees = discovered
                self.isRefreshingWorktrees = false
            } catch {
                guard let self, !Task.isCancelled, self.projectEpoch == epoch else { return }
                self.isRefreshingWorktrees = false
            }
        }
    }

    @discardableResult
    public func selectNextUnreviewedChange() -> Bool {
        guard !changedFiles.isEmpty else { return false }
        let scoped: [ProjectFile]
        if let filter = changesTriageFilter {
            let matching = changedFiles.filter {
                ChangeTriageCategory.classify(path: $0.path) == filter && !isReviewed($0.path)
            }
            scoped =
                matching.isEmpty
                ? changedFiles
                : changedFiles.filter {
                    ChangeTriageCategory.classify(path: $0.path) == filter
                }
        } else {
            scoped = changedFiles
        }
        let startIdx =
            selected.flatMap { cur in
                scoped.firstIndex { $0.path.utf8.elementsEqual(cur.utf8) }
            } ?? -1
        for offset in 1...scoped.count {
            let candidate = scoped[(startIdx + offset) % scoped.count]
            if !isReviewed(candidate.path) {
                if !showsDiff { setDiff(true) }
                openEditor(EditorDestination(path: candidate.path, kind: .changes))
                return true
            }
        }
        return false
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

    func endWorkspaceSession() {
        worktreeTask?.cancel()
        worktreeTask = nil
        worktrees = []
        isRefreshingWorktrees = false
        changesTriageFilter = nil
        projectSearchSession.clear()
        reviewNotesSession.unbindWorkspace()
        checkpointSession.resetForWorkspaceChange()
        latestRawGitChanges = nil
        latestGitHeadRevision = nil
        ignoresWhitespace = false
        editorDrag.clear()
        parkedPrimary = false
        primaryPane.clear()
        companionPane.clear()
        graphOnSide = false
        sideLeads = false
        tabs = EditorTabs()
        sideTabs = EditorTabs()
        focusesSideEditor = false
        inspectedGraphCommit = nil
        displayedColumns.removeAll()
        displayedImageComparisonRevision = nil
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
        branchLabel = "Local folder"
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
