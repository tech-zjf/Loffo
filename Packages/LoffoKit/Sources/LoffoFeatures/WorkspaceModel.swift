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
    @Published public private(set) var changedFiles: [ProjectFile] = [] {
        didSet { changedFilesRevision = UUID() }
    }
    private var publishedChanges: FileListing?
    var quickOpenListing: FileListing? { showsDiff ? publishedChanges : publishedFileTree?.listing }
    private var changedFilesRevision = UUID()
    var quickOpenRevision: UUID { showsDiff ? changedFilesRevision : fileTreeRevision }
    @Published public private(set) var changesError: String?
    @Published public private(set) var changesWarning: String?
    @Published public private(set) var history: [FileCommit] = []
    @Published public private(set) var historyError: String?
    enum HistoryTab { case closed, background, active }
    @Published private(set) var historyTab: HistoryTab = .closed
    public var isGitLogPresented: Bool { historyTab == .active }
    @Published private(set) var graphLayout = CommitGraphLayout()
    @Published public private(set) var repositoryHistory: [FileCommit] = []
    @Published public private(set) var repositoryHistoryError: String?
    @Published public private(set) var repositoryHistoryIsLoading = false
    @Published public private(set) var repositoryHistoryHasMore = false
    private var isFileHistoryPresented = false
    private var historyRefreshRequested = false
    private var historyWorker: Task<Void, Never>?
    private var historyRequest = UUID()
    private var repositoryHistoryWorker: Task<Void, Never>?
    private var repositoryHistoryRequest = UUID()
    private var repositoryHistoryRevision: String?
    private var repositoryHistoryOffset = 0
    @Published private(set) var fileTree: FileTreeNode.Children = .empty
    @Published private(set) var fileTreeRevision = UUID()
    @Published public private(set) var branchLabel = L10n.text("Local folder")
    private enum RootState {
        case closed
        case requested(URL)
        case opened(OpenedWorkspaceRoot)
    }
    @Published private var rootState: RootState = .closed
    public var root: URL? {
        guard case .opened(let root) = rootState else { return nil }
        return root.url
    }
    var displayedRoot: URL? {
        if case .requested(let url) = rootState { return url }
        return root
    }
    private var rootIdentity: WorkspaceRootIdentity? {
        guard case .opened(let root) = rootState else { return nil }
        return root.identity
    }
    private var rootMissingRetryCount = 0
    @Published public private(set) var files: [ProjectFile] = []
    @Published public private(set) var selected: String?
    @Published public private(set) var presentation: CodePresentation? {
        didSet {
            guard let presentation, hunkCursor > 0, hunkCursor >= presentation.hunkStarts.count else {
                return
            }
            hunkCursor = max(0, presentation.hunkStarts.count - 1)
            navigation = nil
        }
    }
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
    @Published public private(set) var showsDiff = false
    @Published public private(set) var navigation: CodeNavigation?
    @Published public private(set) var hunkCursor = 0
    private struct ReviewedVersion {
        let head: String
        let content: UInt64
    }
    @Published private var reviewedFiles: [String: ReviewedVersion] = [:]
    public var reviewed: Bool { selected.map { canReview && isReviewed($0) } ?? false }

    public func isReviewed(_ path: String) -> Bool { reviewedFiles[path] != nil }

    private func invalidateReviews() {
        if !reviewedFiles.isEmpty { reviewedFiles.removeAll() }
    }
    @Published public private(set) var expandsContext = false
    @Published public private(set) var isPreparingSideBySide = false
    @Published public private(set) var sideBySidePreparationError: String?
    public private(set) var sideBySideEnabled = false
    private var sideBySideWorker: Task<Void, Never>?
    private var sideBySideRequest = UUID()
    private var openingTask: Task<Void, Never>?
    private var openingWorkspaceEpoch: UUID?
    private var openingNeedsRescan = false
    private var openingHasContentChanges = false
    private var openingListingRetries = 0
    private let workspace: any WorkspaceReading
    let editorThemes: EditorThemeSettings
    private let syntax: any SyntaxProviding
    private let diff: any DiffComputing
    private let observer: any FileObserving
    private let readAdmission = WorkAdmission(maximumJobs: 2, maximumBytes: 2)
    private let appReadAdmission: WorkAdmission
    private let baselineAdmission: WorkAdmission
    private let projectionWork: ProjectionWork
    let navigationIndices: NavigationIndexStore
    let processingAdmission: WorkAdmission
    let editorContentIndexCache: EditorContentIndexCache
    let thumbnailDisplay: ThumbnailDisplayStore
    let outlineProjectionCache: OutlineProjectionCache?
    private var repositoryLeases: [any ObservationLease] = []
    private var repositoryFileLeases: [URL: any ObservationLease] = [:]
    private var monitoringRetry: Task<Void, Never>?
    private var listingWorker: Task<Void, Never>?
    private var activeRead: CancellableRead?
    private var listingWorkerID = UUID()
    private struct ListingRefreshRequest {
        let readyAt: ContinuousClock.Instant
        let immediate: Bool
        let full: Bool
        let contentOnly: Bool
        let initialListing: FileListing?
    }
    private var pendingListingRefresh: ListingRefreshRequest?
    private var listingGeneration = UUID()
    private var publishedFileTree: FileTreeSnapshot?
    private var completeListing: FileListing? {
        guard let snapshot = publishedFileTree, snapshot.completePaths != nil else { return nil }
        return snapshot.listing
    }
    private var activeFullListing = false
    private var visible = true
    private var lease: (any ObservationLease)?
    private var selectedObservation = UUID()
    private var gate = PublicationGate()
    private var refreshGeneration = UUID()
    private var comparisonValidation = UUID()
    private var confirmedComparisonGeneration: UUID?
    private var projectEpoch = UUID()
    private var worker: Task<Void, Never>?
    private var workerID = UUID()
    private var retiringWorkerID: UUID?
    private var comparisonWorker: Task<DiffResult, any Error>?
    private var comparisonWorkerID = UUID()
    private var refinementWorker: Task<Void, Never>?
    private struct DiffRefinement {
        let stamp: PresentationStamp
        var completed: (presentation: CodePresentation, limited: Bool)?
    }
    private var diffRefinement: DiffRefinement?
    private var refreshRequested = false
    private var userRefreshRequested = false
    private let previews: PreviewCache
    private let videoPreviewProvider: (any VideoPreviewProviding)?
    private(set) var previewWorkspace: OpenedWorkspaceRoot?
    private struct BaselineSelection { let revision: String? }
    private var baseline: BaselineSelection?
    private var changesRevision: String?
    private let openSignposter = OSSignposter(subsystem: "app.loffo", category: "Workspace")

    public init(
        workspace: any WorkspaceReading, syntax: any SyntaxProviding, diff: any DiffComputing,
        observer: any FileObserving, previews: PreviewCache = PreviewCache(),
        videoPreviewProvider: (any VideoPreviewProviding)? = nil,
        appReadAdmission: WorkAdmission = WorkAdmission(maximumJobs: 4, maximumBytes: 4),
        baselineAdmission: WorkAdmission = WorkAdmission(maximumJobs: 8, maximumBytes: 64 * 1_024 * 1_024),
        processingAdmission: WorkAdmission = WorkAdmission(),
        navigationIndices: NavigationIndexStore? = nil,
        editorContentIndexCache: EditorContentIndexCache? = nil,
        outlineProjectionCache: OutlineProjectionCache? = nil,
        thumbnailDisplay: ThumbnailDisplayStore? = nil,
        editorThemes: EditorThemeSettings? = nil
    ) {
        self.workspace = workspace
        self.editorThemes =
            editorThemes ?? EditorThemeSettings(workspace: workspace, admission: processingAdmission)
        self.syntax = syntax
        self.diff = diff
        self.observer = observer
        self.previews = previews
        self.videoPreviewProvider = videoPreviewProvider
        self.appReadAdmission = appReadAdmission
        self.baselineAdmission = baselineAdmission
        self.thumbnailDisplay = thumbnailDisplay ?? ThumbnailDisplayStore(admission: processingAdmission)
        self.processingAdmission = processingAdmission
        self.navigationIndices = navigationIndices ?? NavigationIndexStore(admission: processingAdmission)
        self.editorContentIndexCache =
            editorContentIndexCache
            ?? EditorContentIndexCache(admission: processingAdmission)
        self.outlineProjectionCache = outlineProjectionCache
        self.projectionWork = ProjectionWork(admission: processingAdmission)
    }

    public func open(_ requestedURL: URL) async {
        guard !Task.isCancelled else { return }
        endWorkspaceSession()
        let epoch = projectEpoch
        let openInterval = openSignposter.beginInterval("workspaceOpen")
        defer { openSignposter.endInterval("workspaceOpen", openInterval) }
        openingWorkspaceEpoch = epoch
        rootState = .requested(requestedURL)
        let task = Task { await openWorkspace(requestedURL, epoch: epoch) }
        openingTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if projectEpoch == epoch { openingTask = nil }
    }

    private func openWorkspace(_ requestedURL: URL, epoch: UUID) async {
        defer {
            if openingWorkspaceEpoch == epoch {
                openingWorkspaceEpoch = nil
                openingNeedsRescan = false
                openingHasContentChanges = false
                openingListingRetries = 0
            }
        }
        guard projectEpoch == epoch, !Task.isCancelled else { return }
        var listingEpoch = listingGeneration
        let opened: OpenedWorkspaceRoot
        do {
            opened = try await traceOpenStage("openWorkspaceRoot") {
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
        rootState = .opened(opened)
        let rootLease = await traceOpenStage("rootWatcherSetup") {
            await observer.observeWorkspaceChanges(url) { [weak self] change in
                guard let self, self.projectEpoch == epoch else { return }
                self.workspaceChanged(change)
            }
        }
        guard projectEpoch == epoch else {
            rootLease.cancel()
            return
        }
        repositoryLeases.append(rootLease)
        updateMonitoringStatus()
        do {
            let metadataRoots = try await traceOpenStage("repositoryRootDiscovery") {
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
                let metadataLease = await traceOpenStage("metadataWatcherSetup") {
                    await observer.observeWorkspaceChanges(metadataRoot) { [weak self] change in
                        guard let self, self.projectEpoch == epoch else { return }
                        if url.path.hasPrefix(metadataRoot.path + "/"),
                            !Self.affectsNestedProject(change, project: url, ancestor: metadataRoot)
                        {
                            return
                        }
                        self.workspaceChanged(change)
                    }
                }
                guard projectEpoch == epoch else {
                    metadataLease.cancel()
                    return
                }
                repositoryLeases.append(metadataLease)
                observedPaths.append(path)
            }
            if !metadataRoots.isEmpty {
                while true {
                    listingEpoch = listingGeneration
                    let watchesReady = try await traceOpenStage("repositoryFileWatchBinding") {
                        try await bindStableRepositoryFiles(
                            in: url, epoch: epoch, generation: listingEpoch)
                    }
                    guard watchesReady else {
                        guard projectEpoch == epoch else { return }
                        continue
                    }
                    guard projectEpoch == epoch else { return }
                    guard listingGeneration == listingEpoch else { continue }
                    break
                }
            }

            var listing: FileListing
            var branch: String
            var fileIndex: FileTreeSnapshot
            while true {
                openingNeedsRescan = false
                listingEpoch = listingGeneration
                listing = try await traceOpenStage("initialFileListing") {
                    try await workspace.files(in: url)
                }
                guard projectEpoch == epoch else { return }
                if shouldRestartInitialListing(after: listingEpoch) { continue }
                try await validateWorkspaceRootIdentity(
                    url, epoch: epoch, failure: .workspaceRootChangedWhileOpening)
                branch =
                    listing.usesGitIgnore
                    ? try await traceOpenStage("branchLookup") { try await workspace.branch(in: url) }
                    : L10n.text("Local folder")
                guard projectEpoch == epoch else { return }
                if shouldRestartInitialListing(after: listingEpoch) { continue }
                if metadataRoots.isEmpty, listing.usesGitIgnore {
                    let watchesReady = try await traceOpenStage("repositoryFileWatchBinding") {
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
                fileIndex = try await traceOpenStage("initialFileTreeProjection") {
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

            let needsFollowupListing = openingNeedsRescan || listingGeneration != listingEpoch
            branchLabel = branch
            repositorySupportsChanges = listing.usesGitIgnore
            publishFileTree(fileIndex)
            fileListingWarning = warning(for: listing)
            if listing.usesGitIgnore || showsDiff || needsFollowupListing {
                if openingHasContentChanges { workspace.invalidateRepositoryScans(in: url) }
                enqueueListingRefresh(
                    immediate: true,
                    initialListing: needsFollowupListing ? nil : listing,
                    full: needsFollowupListing)
            }
        } catch is CancellationError {
            return
        } catch {
            guard projectEpoch == epoch, listingGeneration == listingEpoch else { return }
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

    private func traceOpenStage<Value>(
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
        releaseVideoPreview()
        sideBySideWorker?.cancel()
        sideBySideWorker = nil
        sideBySideRequest = UUID()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        supersedeWorker()
        gate.reset()
        baseline = nil
        selected = path
        isPresentationStale = false
        hunkCursor = 0
        navigation = nil
        resetFileHistory()
        if isFileHistoryPresented { refreshHistory(in: root, path: path) }
        error = nil
        presentation = cachedPresentation(path: path)
        if PreviewMediaKind.classify(path: path) == .image,
            let cached = previews.imageValue(workspace: previewWorkspace, path: path)
        {
            filePreview = .image(cached)
        } else if PreviewMediaKind.classify(path: path) == .pdf,
            let cached = previews.pdfValue(workspace: previewWorkspace, path: path)
        {
            filePreview = .pdf(cached)
        } else {
            filePreview = .none
        }
        lease?.cancel()
        let observation = UUID()
        selectedObservation = observation
        let isPolicyPath = Self.isRepositoryPolicyPath(path)
        lease = observer.observeFileChanges(
            root.appendingPathComponent(path),
            onChange: { [weak self] change in
                guard let self, self.selectedObservation == observation, self.selected == path else { return }
                self.enqueueSelectedRefresh(reason: isPolicyPath ? .validate : .file(change))
            },
            onStatusChange: { [weak self] in
                guard let self, self.selectedObservation == observation, self.selected == path else { return }
                self.updateMonitoringStatus()
            })
        updateMonitoringStatus()
        refresh(immediate: true)
    }

    private func updateMonitoringStatus() {
        monitoringAvailable =
            !repositoryLeases.isEmpty && repositoryLeases.allSatisfy(\.isActive)
            && repositoryFileLeases.values.allSatisfy(\.isActive)
            && (lease?.isActive ?? true)
        if !monitoringAvailable { invalidateReviews() }
        if !monitoringAvailable && root != nil { scheduleMonitoringRetry() }
    }

    private func noteWorkspaceRootTemporarilyUnavailable() {
        monitoringAvailable = false
        invalidateReviews()
        scheduleMonitoringRetry()
    }

    private func warning(for listing: FileListing) -> String? {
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
                        self.rootMissingRetryCount = 0
                    } catch is CancellationError {
                        return
                    } catch let failure as WorkspaceFailure {
                        if case .workspaceRootTemporarilyUnavailable = failure {
                            self.rootMissingRetryCount += 1
                            if self.rootMissingRetryCount >= 3 {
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
                for lease in self.repositoryLeases { await lease.retry() }
                for lease in self.repositoryFileLeases.values { await lease.retry() }
                await self.lease?.retry()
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
        historyWorker?.cancel()
        historyWorker = nil
        historyRequest = UUID()
        history = []
        historyError = nil
    }

    private func refreshHistory(in root: URL, path: String, allowCache: Bool = true) {
        guard let previewWorkspace, let cacheGeneration = previews.generation(for: previewWorkspace)
        else { return }
        historyWorker?.cancel()
        let epoch = projectEpoch
        historyRequest = UUID()
        let request = historyRequest
        let cacheKey = WorkspaceRevisionKey(
            workspace: previewWorkspace, revision: changesRevision, path: path)
        let cached =
            allowCache && monitoringAvailable && !historyRefreshRequested
            ? cacheKey.flatMap { previews.fileHistories.value(for: $0) } : nil
        historyWorker = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.projectEpoch == epoch && self.historyRequest == request { self.historyWorker = nil }
            }
            do {
                let history: FileHistorySnapshot
                if let cached {
                    history = FileHistorySnapshot(commits: cached, revision: cacheKey?.revision)
                } else {
                    history = try await self.workspace.fileHistory(in: root, path: path)
                }
                guard self.projectEpoch == epoch && self.selected == path && self.historyRequest == request
                else { return }
                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                guard !Task.isCancelled, self.projectEpoch == epoch, self.selected == path,
                    self.historyRequest == request
                else { return }
                if cached == nil, self.previews.isCurrent(cacheGeneration, workspace: previewWorkspace),
                    let key = WorkspaceRevisionKey(
                        workspace: previewWorkspace, revision: history.revision, path: path)
                {
                    let bytes = history.commits.reduce(0) {
                        $0 + $1.subject.utf8.count + $1.id.utf8.count + $1.author.utf8.count
                            + $1.parents.reduce(0) { $0 + $1.utf8.count } + 128
                    }
                    self.previews.fileHistories.insert(history.commits, for: key, estimatedBytes: bytes)
                }
                self.history = history.commits
                self.historyError = nil
            } catch is CancellationError { return } catch {
                if self.projectEpoch == epoch && self.selected == path && self.historyRequest == request {
                    if let failure = error as? WorkspaceFailure,
                        case .workspaceRootTemporarilyUnavailable = failure
                    {
                        self.noteWorkspaceRootTemporarilyUnavailable()
                    }
                    if Self.isWorkspaceRootReplacement(error) {
                        self.invalidateWorkspaceAfterRootReplacement(root)
                    } else {
                        self.historyError = error.localizedDescription
                    }
                }
            }
        }
    }

    public func setGitLogPresented(_ presented: Bool) {
        let tab: HistoryTab = presented ? .active : .closed
        guard historyTab != tab, !presented || showsDiff else { return }
        historyTab = tab
        if presented {
            loadRepositoryHistory(reset: true)
        } else {
            resetRepositoryHistory()
        }
    }

    func showDocumentTab() {
        guard isGitLogPresented else { return }
        historyTab = .background
        resetRepositoryHistory()
    }

    public func loadMoreRepositoryHistory() {
        loadRepositoryHistory(reset: false)
    }

    private func resetRepositoryHistory() {
        repositoryHistoryWorker?.cancel()
        repositoryHistoryWorker = nil
        repositoryHistoryRequest = UUID()
        repositoryHistory = []
        graphLayout = CommitGraphLayout()
        repositoryHistoryError = nil
        repositoryHistoryIsLoading = false
        repositoryHistoryHasMore = false
        repositoryHistoryRevision = nil
        repositoryHistoryOffset = 0
    }

    private func loadRepositoryHistory(reset: Bool) {
        guard isGitLogPresented, let root else { return }
        if !reset && (repositoryHistoryIsLoading || !repositoryHistoryHasMore) { return }
        if reset { resetRepositoryHistory() }
        let epoch = projectEpoch
        let request = UUID()
        repositoryHistoryRequest = request
        let revision = reset ? nil : repositoryHistoryRevision
        let offset = reset ? 0 : repositoryHistoryOffset
        repositoryHistoryIsLoading = true
        repositoryHistoryWorker = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.projectEpoch == epoch && self.repositoryHistoryRequest == request {
                    self.repositoryHistoryIsLoading = false
                    self.repositoryHistoryWorker = nil
                }
            }
            do {
                let page = try await self.workspace.repositoryHistory(
                    in: root, revision: revision, offset: offset, limit: 30)
                guard self.projectEpoch == epoch, self.repositoryHistoryRequest == request,
                    self.isGitLogPresented, revision == nil || revision == page.revision
                else { return }
                try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                guard self.projectEpoch == epoch, self.repositoryHistoryRequest == request,
                    self.isGitLogPresented, revision == nil || revision == page.revision
                else { return }
                let prior = self.graphLayout
                let graph = try await self.projectionWork.run(bytes: 512 * 1024) {
                    var layout = prior
                    try layout.append(page.commits)
                    return layout
                }
                guard self.projectEpoch == epoch, self.repositoryHistoryRequest == request,
                    self.isGitLogPresented, revision == nil || revision == page.revision
                else { return }
                self.graphLayout = graph
                if reset {
                    self.repositoryHistory = page.commits
                } else {
                    self.repositoryHistory.append(contentsOf: page.commits)
                }
                self.repositoryHistoryRevision = page.revision
                self.repositoryHistoryOffset = page.nextOffset
                self.repositoryHistoryHasMore = page.hasMore
                self.repositoryHistoryError = nil
            } catch is CancellationError { return } catch {
                guard self.projectEpoch == epoch, self.repositoryHistoryRequest == request else { return }
                if let failure = error as? WorkspaceFailure,
                    case .workspaceRootTemporarilyUnavailable = failure
                {
                    self.noteWorkspaceRootTemporarilyUnavailable()
                }
                if Self.isWorkspaceRootReplacement(error) {
                    self.invalidateWorkspaceAfterRootReplacement(root)
                } else {
                    self.repositoryHistoryError = error.localizedDescription
                    if reset { self.repositoryHistory = [] }
                    self.repositoryHistoryHasMore = false
                }
            }
        }
    }

    public func setDiff(_ enabled: Bool) {
        guard showsDiff != enabled else { return }
        supersedeWorker()
        sideBySideWorker?.cancel()
        sideBySideWorker = nil
        sideBySideRequest = UUID()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        showsDiff = enabled
        hunkCursor = 0
        navigation = nil
        if !enabled { setGitLogPresented(false) }
        refreshFiles(immediate: true)
        gate.reset()
        baseline = nil
        error = nil
        isPresentationStale = false
        presentation = selected.flatMap { cachedPresentation(path: $0) }
        refresh(immediate: true)
    }

    public func setSideBySideEnabled(_ enabled: Bool) {
        guard sideBySideEnabled != enabled else { return }
        sideBySideEnabled = enabled
        sideBySideWorker?.cancel()
        sideBySideWorker = nil
        sideBySideRequest = UUID()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        guard let current = presentation, showsDiff else { return }
        if enabled {
            if current.comparisonSyntax != nil, gate.accepted != nil {
                prepareSideBySideProjection()
            } else {
                isPreparingSideBySide = current.diff != nil
            }
        } else if current.sideBySide != nil {
            presentation = current.withSideBySide(nil)
            if let previewWorkspace, let generation = previews.generation(for: previewWorkspace) {
                cachePresentation(
                    path: selected ?? "", version: gate.accepted?.contentVersion ?? 0,
                    generation: generation)
            }
        }
    }

    private func prepareSideBySideProjection() {
        guard sideBySideEnabled, showsDiff, let current = presentation, let result = current.diff,
            let comparisonSyntax = current.comparisonSyntax, let previewWorkspace, let selected,
            let stamp = gate.accepted
        else { return }
        guard let cacheGeneration = previews.generation(for: previewWorkspace) else { return }
        let request = sideBySideRequest
        let intent = gate.intent
        let generation = refreshGeneration
        let presentationID = current.id
        let projectionWork = projectionWork
        isPreparingSideBySide = true
        sideBySidePreparationError = nil
        sideBySideWorker = Task { [weak self] in
            do {
                let cost =
                    8 * 1_024 * 1_024 + comparisonSyntax.inputBytes * 4
                    + result.lines.count * 192 + comparisonSyntax.estimatedSpanBytes
                let projection = try await projectionWork.run(bytes: cost) {
                    try SideBySideProjection.cancellable(
                        result: result, beforeSyntax: comparisonSyntax.before.spans,
                        afterSyntax: comparisonSyntax.after.spans)
                }
                guard let self, !Task.isCancelled, self.sideBySideEnabled, self.showsDiff,
                    self.sideBySideRequest == request, self.gate.intent == intent,
                    self.refreshGeneration == generation, self.presentation?.id == presentationID
                else { return }
                self.presentation = current.withSideBySide(projection)
                self.isPreparingSideBySide = false
                self.sideBySideWorker = nil
                self.cachePresentation(
                    path: selected, version: stamp.contentVersion, generation: cacheGeneration)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.sideBySideRequest == request,
                    self.gate.intent == intent, self.presentation?.id == presentationID
                else { return }
                self.isPreparingSideBySide = false
                self.sideBySideWorker = nil
                self.sideBySidePreparationError = error.localizedDescription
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
            if let selected, reviewedFiles[selected] != nil { reviewedFiles.removeValue(forKey: selected) }
            releaseVideoPreview()
            filePreview = .none
        }
        sideBySideWorker?.cancel()
        sideBySideWorker = nil
        sideBySideRequest = UUID()
        isPreparingSideBySide =
            sideBySideEnabled && showsDiff
            && presentation?.diff != nil && presentation?.sideBySide == nil
        sideBySidePreparationError = nil
        updateMonitoringStatus()
        refreshGeneration = UUID()
        if !showsDiff || gate.accepted == nil { cancelRefinement() }
        if !reason.preservesComparisonWork { invalidateComparisonWork() }
        userRefreshRequested = userRefreshRequested || immediate
        refreshRequested = true
        startSelectedRefreshIfNeeded(immediate: immediate)
    }

    private func startSelectedRefreshIfNeeded(immediate: Bool = false) {
        guard refreshRequested, visible || userRefreshRequested else { return }
        isUpdating = true
        guard worker == nil else { return }
        let id = UUID()
        workerID = id
        worker = Task { [weak self] in
            guard let self else { return }
            // A fixed delay coalesces bursts without resetting the timer on every event.
            if !immediate { try? await Task.sleep(for: .milliseconds(40)) }
            while self.refreshRequested && (self.visible || self.userRefreshRequested) && !Task.isCancelled {
                self.refreshRequested = false
                let explicitRequest = self.userRefreshRequested
                let generation = self.refreshGeneration
                let validation = self.comparisonValidation
                self.userRefreshRequested = false
                await self.updateSelected()
                // Background invalidation must not silently discard a pending explicit selection
                // merely because its window became occluded while the read was in flight.
                if explicitRequest && !Task.isCancelled
                    && (self.refreshGeneration != generation || self.comparisonValidation != validation)
                {
                    self.refreshRequested = true
                    self.userRefreshRequested = true
                }
            }
            if self.workerID == id && self.worker != nil {
                self.isUpdating = false
                self.worker = nil
            } else if self.retiringWorkerID == id {
                self.retiringWorkerID = nil
                if self.refreshRequested, self.worker?.isCancelled == true { self.supersedeWorker() }
            }
            if self.worker == nil && self.refreshRequested && (self.visible || self.userRefreshRequested) {
                self.startSelectedRefreshIfNeeded(immediate: self.userRefreshRequested)
            }
        }
    }

    private func invalidateComparisonWork() {
        comparisonValidation = UUID()
        confirmedComparisonGeneration = nil
        comparisonWorker?.cancel()
    }

    private func cancelRefinement() {
        refinementWorker?.cancel()
        refinementWorker = nil
        diffRefinement = nil
    }

    private func supersedeWorker() {
        activeRead?.cancel()
        activeRead = nil
        guard let worker else { return }
        worker.cancel()
        guard retiringWorkerID == nil else { return }
        retiringWorkerID = workerID
        self.worker = nil
    }

    private func updateSelected() async {
        guard let root, let selected, let previewWorkspace else { return }
        let intent = gate.intent
        let generation = refreshGeneration
        let validation = comparisonValidation
        let epoch = projectEpoch
        let comparison = showsDiff
        guard let cacheGeneration = previews.generation(for: previewWorkspace) else { return }
        isUpdating = true
        do {
            if comparison && changesError != nil {
                presentation = nil
                isPresentationStale = false
                return
            }
            if comparison && changedFiles.first(where: { $0.path == selected })?.changeKind == .conflicted {
                throw WorkspaceFailure.unsupportedComparison(
                    "This file has unresolved Git conflicts. Resolve them before reviewing the change.")
            }
            if comparison
                && changedFiles.first(where: { $0.path == selected })?.hasUnsupportedGitType == true
            {
                throw WorkspaceFailure.unsupportedComparison(
                    "Symbolic links and submodules cannot be reviewed as text files.")
            }
            let isDeleted =
                comparison && changedFiles.first(where: { $0.path == selected })?.changeKind == .deleted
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
                if !keepsCachedPreview { filePreview = .loading(mediaKind) }
                switch mediaKind {
                case .image:
                    let preview = try await workspace.imagePreview(
                        in: root, path: selected, expectedRootIdentity: rootIdentity)
                    guard gate.intent == intent, refreshGeneration == generation else { return }
                    filePreview = .image(preview)
                    previews.insertImage(
                        preview, workspace: previewWorkspace, path: selected, generation: cacheGeneration)
                case .pdf:
                    let preview = try await workspace.pdfPreview(
                        in: root, path: selected, expectedRootIdentity: rootIdentity)
                    guard gate.intent == intent, refreshGeneration == generation else { return }
                    filePreview = .pdf(preview)
                    previews.insertPDF(
                        preview, workspace: previewWorkspace, path: selected, generation: cacheGeneration)
                case .video:
                    guard let videoPreviewProvider else {
                        throw VideoPreviewFailure.providerUnavailable
                    }
                    let playback = try await videoPreviewProvider.open(
                        in: root, path: selected, expectedRootIdentity: rootIdentity)
                    guard gate.intent == intent, refreshGeneration == generation else {
                        playback.close()
                        return
                    }
                    filePreview = .video(playback)
                }
                presentation = nil
                error = nil
                isPresentationStale = false
                return
            }
            releaseVideoPreview()
            filePreview = .none
            let snapshot = try await readSelectedSnapshot(
                root: root, path: selected, allowMissing: isDeleted)
            guard gate.intent == intent, refreshGeneration == generation,
                !comparison || comparisonValidation == validation
            else { return }
            isPresentationStale = false
            if comparison {
                if changedFiles.first(where: { $0.path == selected })?.hasModeChange == true {
                    throw WorkspaceFailure.unsupportedComparison(
                        "File mode changes are not yet supported. This change cannot be reviewed here.")
                }
                try snapshot.content.validateComparisonLineEndings()
                if let revision = baseline?.revision, revision == changesRevision,
                    let accepted = gate.accepted, accepted.contentVersion == snapshot.version,
                    accepted.refinement > 0 || diffRefinement?.stamp == accepted
                {
                    try await workspace.validateComparison(in: root, path: selected)
                    guard gate.intent == intent, refreshGeneration == generation,
                        comparisonValidation == validation
                    else { return }
                    error = nil
                    confirmedComparisonGeneration = generation
                    publishValidatedRefinement(path: selected, cacheGeneration: cacheGeneration)
                    if isPreparingSideBySide, sideBySideWorker == nil { prepareSideBySideProjection() }
                    return
                }
                cancelRefinement()
                try await baselineAdmission.acquire(bytes: BaselineLease.reservedBytes)
                let baselineLease = BaselineLease(admission: baselineAdmission)
                guard !Task.isCancelled, gate.intent == intent, refreshGeneration == generation,
                    comparisonValidation == validation
                else { return }
                let base: BaselineSnapshot
                if let key = WorkspaceRevisionKey(
                    workspace: previewWorkspace, revision: changesRevision, path: selected),
                    let cached = previews.baselines.value(for: key),
                    try await workspace.validateComparisonRevision(
                        in: root, path: selected, revision: key.revision)
                {
                    guard gate.intent == intent, refreshGeneration == generation,
                        comparisonValidation == validation
                    else { return }
                    base = cached
                } else {
                    guard !Task.isCancelled, gate.intent == intent, refreshGeneration == generation,
                        comparisonValidation == validation
                    else { return }
                    let input = try await workspace.baseline(
                        in: root, path: selected, workingText: snapshot.text)
                    guard gate.intent == intent, refreshGeneration == generation,
                        comparisonValidation == validation
                    else { return }
                    base = try await BaselineSnapshot.capture(input, work: projectionWork)
                    guard gate.intent == intent, refreshGeneration == generation,
                        comparisonValidation == validation
                    else { return }
                    if previews.isCurrent(cacheGeneration, workspace: previewWorkspace),
                        let key = WorkspaceRevisionKey(
                            workspace: previewWorkspace, revision: base.revision, path: selected)
                    {
                        previews.baselines.insert(base, for: key, estimatedBytes: base.estimatedBytes)
                    }
                }
                if let changesRevision, let revision = base.revision, changesRevision != revision {
                    // The active repository scan owns publication of its revision. Replacing it
                    // here would restart the same validation on each explicit Diff retry.
                    if listingWorker == nil || (!visible && pendingListingRefresh?.immediate == false) {
                        refreshFiles(immediate: true)
                    }
                    return
                }
                let stamp = PresentationStamp(intent: intent, contentVersion: snapshot.version)
                if let accepted = gate.accepted, accepted.intent == intent,
                    accepted.contentVersion == snapshot.version, accepted.refinement > 0,
                    baseline?.revision == base.revision
                {
                    error = nil
                    confirmedComparisonGeneration = generation
                    if isPreparingSideBySide { prepareSideBySideProjection() }
                    return
                }
                func comparisonCanContinue() -> Bool {
                    guard !Task.isCancelled, gate.intent == intent, comparisonValidation == validation,
                        projectEpoch == epoch, changesError == nil
                    else { return false }
                    if let changesRevision, let revision = base.revision, changesRevision != revision {
                        return false
                    }
                    return refreshGeneration == generation
                        || (refreshRequested && monitoringAvailable && base.revision != nil
                            && base.revision == changesRevision)
                }
                let diff = diff
                let comparison = Task { [base, baselineLease] in
                    defer { withExtendedLifetime(baselineLease) {} }
                    return try await diff.compare(before: base.text, after: snapshot.text)
                }
                let comparisonID = UUID()
                comparisonWorkerID = comparisonID
                comparisonWorker = comparison
                defer {
                    if comparisonWorkerID == comparisonID { comparisonWorker = nil }
                }
                let result = try await comparison.value
                guard comparisonCanContinue() else { return }
                let projectionCost =
                    8 * 1_024 * 1_024 + (snapshot.byteCount + base.text.utf8.count) * 4
                    + result.lines.count * 192
                let expandedContext = expandsContext
                let initialProjection = try await projectionWork.run(bytes: projectionCost) {
                    try TextLimits.validatePresentationRows(result.lines.lazy.map(\.text))
                    return try UnifiedProjection.cancellable(result: result, expanded: expandedContext)
                }
                guard comparisonCanContinue() else { return }
                try await validateWorkspaceRootIdentity(root, epoch: epoch)
                guard comparisonCanContinue() else { return }
                if refreshGeneration != generation {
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
                let isCurrent = refreshGeneration == generation
                error = nil
                if gate.accept(stamp) {
                    baseline = BaselineSelection(revision: base.revision)
                    presentation = CodePresentation(result: result, unified: initialProjection)
                    isPreparingSideBySide = sideBySideEnabled
                    baselineLabel = base.label
                } else if gate.accepted != stamp || !isCurrent {
                    return
                }
                guard isCurrent else { return }
                confirmedComparisonGeneration = generation
                if let reviewed = reviewedFiles[selected],
                    reviewed.head != base.revision || reviewed.content != snapshot.version
                {
                    reviewedFiles.removeValue(forKey: selected)
                }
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
                    if gate.accept(.init(intent: intent, contentVersion: snapshot.version, refinement: 1)),
                        presentation?.id != cached.id
                    {
                        presentation = cached
                    }
                    return
                }
                if gate.accept(stamp) {
                    presentation = CodePresentation(reading: snapshot)
                    cachePresentation(path: selected, version: snapshot.version, generation: cacheGeneration)
                    error = nil
                } else if gate.accepted != stamp {
                    return
                }
                scheduleReadingRefinement(
                    snapshot: snapshot, path: selected,
                    intent: intent, generation: generation, cacheGeneration: cacheGeneration)
            }
        } catch is CancellationError {
            return
        } catch {
            guard gate.intent == intent, refreshGeneration == generation,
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
            let keepsLastReadablePresentation =
                !comparison && presentation != nil && PreviewMediaKind.classify(path: selected) == nil
            gate.reset()
            cancelRefinement()
            baseline = nil
            if !keepsLastReadablePresentation { presentation = nil }
            isPresentationStale = keepsLastReadablePresentation
            releaseVideoPreview()
            isPreparingSideBySide = false
            previews.remove(workspace: previewWorkspace, path: selected, comparison: comparison)
            self.error = error.localizedDescription
            if let mediaKind = PreviewMediaKind.classify(path: selected) {
                filePreview = .unavailable(mediaKind, error.localizedDescription)
            } else {
                filePreview = .none
            }
        }
    }

    private func readSelectedSnapshot(root: URL, path: String, allowMissing: Bool) async throws
        -> TextSnapshot
    {
        let operation = CancellableRead()
        activeRead = operation
        defer {
            if activeRead === operation { activeRead = nil }
        }
        return try await operation.run(
            workspace: workspace, windowAdmission: readAdmission, appAdmission: appReadAdmission,
            root: root, path: path, allowMissing: allowMissing, expectedRootIdentity: rootIdentity)
    }

    private func releaseVideoPreview() {
        guard case .video(let playback) = filePreview else { return }
        filePreview = .none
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
            guard let self, !Task.isCancelled, self.gate.intent == intent,
                self.refreshGeneration == generation,
                self.gate.accept(
                    PresentationStamp(intent: intent, contentVersion: snapshot.version, refinement: 1))
            else { return }
            self.presentation = CodePresentation(
                reading: snapshot, syntax: spans.spans, syntaxLimited: spans.isLimited)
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
            guard !Task.isCancelled, self?.gate.accepted == stamp
            else { return }
            let newSpans = await syntax.highlightsWithStatus(for: snapshot)
            guard !Task.isCancelled, self?.gate.accepted == stamp,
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
            guard let self, !Task.isCancelled, self.gate.accepted == stamp,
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
            gate.accepted == refinement.stamp, confirmedComparisonGeneration == refreshGeneration
        else { return }
        diffRefinement = nil
        let stamp = refinement.stamp
        if !result.limited {
            guard
                gate.accept(.init(intent: stamp.intent, contentVersion: stamp.contentVersion, refinement: 1))
            else { return }
        }
        sideBySideWorker?.cancel()
        sideBySideWorker = nil
        sideBySideRequest = UUID()
        presentation = result.presentation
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
            refinement: gate.accepted?.refinement ?? 0, generation: generation)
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
        guard let starts = presentation?.hunkStarts else { return }
        guard !starts.isEmpty else { return }
        hunkCursor = (hunkCursor + delta % starts.count + starts.count) % starts.count
        navigation = CodeNavigation(line: starts[hunkCursor])
    }

    public func navigateToLine(_ line: Int) {
        navigation = CodeNavigation(line: line)
    }

    public var canReview: Bool {
        showsDiff && monitoringAvailable && !isUpdating && !refreshRequested && pendingListingRefresh == nil
            && error == nil
            && !isRefreshingFiles && changesError == nil
            && confirmedComparisonGeneration == refreshGeneration
            && baseline?.revision == changesRevision
            && presentation?.diff?.isCoarse == false
            && changedFiles.contains {
                $0.path == selected && $0.changeKind != .conflicted && !$0.hasModeChange
                    && !$0.hasUnsupportedGitType
            }
    }
    public func markReviewed() {
        guard canReview, let selected, let head = changesRevision, let content = gate.accepted?.contentVersion
        else { return }
        reviewedFiles[selected] = ReviewedVersion(head: head, content: content)
    }

    public func toggleContext() {
        expandsContext.toggle()
        gate.reset()
        refresh()
    }

    public func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        if value {
            guard root != nil, openingWorkspaceEpoch == nil else { return }
            if !monitoringAvailable {
                reload()
            } else {
                startListingRefreshIfNeeded()
                startSelectedRefreshIfNeeded(immediate: true)
                if listingWorker == nil { refreshOpenHistoriesIfNeeded() }
            }
            return
        }

        guard let selected, let mediaKind = PreviewMediaKind.classify(path: selected) else { return }

        // Invalidate any media open that is suspended across an async boundary. If it finishes
        // later, updateSelected closes the returned playback instead of retaining it offscreen.
        refreshGeneration = UUID()
        refreshRequested = true
        userRefreshRequested = false
        supersedeWorker()
        switch mediaKind {
        case .image, .pdf:
            filePreview = .none
        case .video:
            releaseVideoPreview()
        }
    }

    public func refreshFiles(immediate: Bool = false) {
        enqueueListingRefresh(immediate: immediate, initialListing: nil)
    }

    private func bindRepositoryFiles(_ files: [URL]) {
        let desired = Set(files)
        for path in repositoryFileLeases.keys where !desired.contains(path) {
            repositoryFileLeases.removeValue(forKey: path)?.cancel()
        }
        for path in desired where repositoryFileLeases[path] == nil {
            repositoryFileLeases[path] = observer.observe(
                path, onChange: { [weak self] in self?.workspaceChanged(.rescan) },
                onStatusChange: { [weak self] in self?.updateMonitoringStatus() })
        }
        updateMonitoringStatus()
    }

    private func bindStableRepositoryFiles(in root: URL, epoch: UUID, generation: UUID) async throws -> Bool {
        var files = try await workspace.repositoryObservationFiles(in: root)
        for _ in 0..<4 {
            guard projectEpoch == epoch, listingGeneration == generation else { return false }
            bindRepositoryFiles(files)
            for path in files.sorted(by: { $0.path < $1.path }) {
                await repositoryFileLeases[path]?.waitUntilReady()
                guard projectEpoch == epoch, listingGeneration == generation else { return false }
            }
            // Revalidation must start after the watchers exist; joining an older in-flight scan
            // would leave changes between discovery and subscription unobserved.
            let current = try await workspace.revalidateRepositoryObservationFiles(in: root)
            guard projectEpoch == epoch, listingGeneration == generation else { return false }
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
        changesWarning = nil
        publishedChanges = nil
        changedFiles = []
        invalidateReviews()
    }

    private func publishFileTree(_ snapshot: FileTreeSnapshot) {
        let treeChanged = publishedFileTree?.treeID != snapshot.treeID
        publishedFileTree = snapshot
        if treeChanged {
            files = snapshot.listing.files
            fileTree = snapshot.nodes
            fileTreeRevision = UUID()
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
            if openingWorkspaceEpoch == projectEpoch {
                openingNeedsRescan = true
                listingGeneration = UUID()
            } else {
                refreshFiles()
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
            guard path.hasPrefix(prefix) else {
                policy = true
                break
            }
            let relative = String(path.dropFirst(prefix.count))
            if Self.isRepositoryPolicyPath(relative) {
                policy = true
                break
            }
            if reviewedFiles[relative] != nil { reviewedFiles.removeValue(forKey: relative) }
            if publishedFileTree?.completePaths?.contains(relative) != true { full = true }
        }
        if policy { invalidateRepositoryState() }
        if openingWorkspaceEpoch == projectEpoch {
            if structural || policy {
                openingNeedsRescan = true
                listingGeneration = UUID()
            } else {
                openingHasContentChanges = true
            }
            return
        }
        enqueueListingRefresh(immediate: false, initialListing: nil, full: full || policy)
    }

    private func shouldRestartInitialListing(after epoch: UUID) -> Bool {
        guard listingGeneration != epoch || openingNeedsRescan else { return false }
        guard openingListingRetries < 2 else {
            openingNeedsRescan = true
            return false
        }
        openingListingRetries += 1
        return true
    }

    private func invalidateRepositoryState() {
        invalidateReviews()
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

    private func enqueueListingRefresh(immediate: Bool, initialListing: FileListing?, full: Bool = true) {
        guard let root else { return }
        let previous = pendingListingRefresh
        let userRequested = immediate || previous?.immediate == true
        let contentOnly = !full && !immediate && initialListing == nil
        let now = ContinuousClock.now
        pendingListingRefresh = ListingRefreshRequest(
            readyAt: userRequested ? now : (previous?.readyAt ?? now + .milliseconds(250)),
            immediate: userRequested,
            full: full || activeFullListing || previous?.full == true || initialListing != nil,
            contentOnly: contentOnly && previous?.contentOnly != false,
            initialListing: initialListing)
        listingGeneration = UUID()
        if showsDiff && !contentOnly && initialListing == nil {
            invalidateComparisonWork()
        }
        if initialListing == nil { workspace.invalidateRepositoryScans(in: root) }
        updateMonitoringStatus()
        isRefreshingFiles = true
        startListingRefreshIfNeeded()
    }

    private func startListingRefreshIfNeeded() {
        guard let root, let pendingListingRefresh, visible || pendingListingRefresh.immediate,
            listingWorker == nil
        else { return }
        let workerID = UUID()
        let epoch = projectEpoch
        listingWorkerID = workerID
        listingWorker = Task { [weak self] in
            guard let self else { return }
            while let queued = self.pendingListingRefresh, self.visible || queued.immediate, !Task.isCancelled
            {
                // Coalesce into the pending request until its first deadline. Taking a generation
                // before this wait would make every new batch discard work before it even starts.
                if queued.readyAt > .now {
                    do { try await Task.sleep(until: queued.readyAt) } catch { break }
                }
                guard !Task.isCancelled, self.listingWorkerID == workerID, self.projectEpoch == epoch,
                    let request = self.pendingListingRefresh, self.visible || request.immediate
                else { break }
                self.pendingListingRefresh = nil
                let userRequested = request.immediate
                let initialListing = request.initialListing
                let fullListing = request.full
                self.activeFullListing = fullListing
                defer {
                    if self.listingWorkerID == workerID { self.activeFullListing = false }
                }
                let generation = self.listingGeneration
                do {
                    let listing: FileListing
                    let publishedListing = initialListing ?? (fullListing ? nil : self.completeListing)
                    if let publishedListing {
                        listing = publishedListing
                    } else {
                        listing = try await self.workspace.files(in: root)
                    }
                    guard self.projectEpoch == epoch, self.listingGeneration == generation else { continue }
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
                            ? try await self.workspace.branch(in: root) : L10n.text("Local folder"))
                    guard self.projectEpoch == epoch, self.listingGeneration == generation else { continue }
                    try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                    let fileIndex: FileTreeSnapshot?
                    if publishedListing == nil {
                        fileIndex = try await self.navigationIndices.snapshot(
                            for: listing, previous: self.publishedFileTree)
                    } else {
                        fileIndex = nil
                    }
                    guard self.projectEpoch == epoch, self.listingGeneration == generation else { continue }
                    try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                    guard self.projectEpoch == epoch, self.listingGeneration == generation else { continue }
                    self.branchLabel = branch
                    self.repositorySupportsChanges = listing.usesGitIgnore
                    if let fileIndex { self.publishFileTree(fileIndex) }
                    if self.showsDiff || listing.usesGitIgnore {
                        do {
                            let (changes, changedListing) = try await self.scanChanges(
                                in: root, previous: self.publishedChanges)
                            guard self.projectEpoch == epoch, self.listingGeneration == generation else {
                                continue
                            }
                            try await self.validateWorkspaceRootIdentity(root, epoch: epoch)
                            guard self.projectEpoch == epoch, self.listingGeneration == generation else {
                                continue
                            }
                            if changes.isLimited {
                                self.changesError = L10n.text("The changed-file listing is incomplete.")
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
                                self.history = []
                                self.historyError = nil
                                self.refreshHistory(in: root, path: path, allowCache: false)
                            }
                            let revisionChanged = self.changesRevision != changes.revision
                            if (self.changesRevision != nil && revisionChanged && self.showsDiff)
                                || (self.baseline != nil && self.baseline?.revision != changes.revision)
                            {
                                self.invalidateComparisonWork()
                                self.cancelRefinement()
                                self.gate.reset()
                                self.baseline = nil
                                self.presentation = nil
                                self.isPresentationStale = false
                                self.invalidateReviews()
                            }
                            self.changesRevision = changes.revision
                            self.changesWarning =
                                changes.issue == .filteredPathsOmitted
                                ? L10n.text("Paths with Git filters are excluded from Changes.") : nil
                            self.publishedChanges = changes
                            if changedListing {
                                self.changedFiles = changes.files
                                if !self.reviewedFiles.isEmpty {
                                    let reviewable = Set(
                                        changes.files.filter {
                                            $0.changeKind != .conflicted && !$0.hasModeChange
                                                && !$0.hasUnsupportedGitType
                                        }.map(\.path))
                                    self.reviewedFiles = self.reviewedFiles.filter {
                                        reviewable.contains($0.key)
                                    }
                                }
                            }
                            self.changesError = nil
                            if self.isGitLogPresented && !self.historyRefreshRequested
                                && self.repositoryHistoryRevision != changes.revision
                                && !self.repositoryHistoryIsLoading
                            {
                                self.loadRepositoryHistory(reset: true)
                            }
                        } catch {
                            guard self.listingWorkerID == workerID,
                                self.projectEpoch == epoch, self.listingGeneration == generation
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
                            if self.projectEpoch == epoch && self.listingGeneration == generation {
                                self.changesError = error.localizedDescription
                                self.invalidateChanges(in: root)
                            }
                        }
                    } else {
                        self.changesRevision = nil
                        self.clearChangedFiles()
                        self.changesError = nil
                    }
                    guard self.projectEpoch == epoch, self.listingGeneration == generation else { continue }
                    if initialListing == nil || self.showsDiff {
                        self.enqueueSelectedRefresh(
                            immediate: userRequested,
                            reason: request.contentOnly ? .repositoryContents : .validate)
                    }
                    self.fileListingWarning = self.warning(for: listing)
                } catch is CancellationError { break } catch {
                    guard self.listingWorkerID == workerID,
                        self.projectEpoch == epoch, self.listingGeneration == generation
                    else { continue }
                    if let failure = error as? WorkspaceFailure,
                        case .workspaceRootTemporarilyUnavailable = failure
                    {
                        self.noteWorkspaceRootTemporarilyUnavailable()
                    }
                    if self.projectEpoch == epoch && self.listingGeneration == generation {
                        if let failure = error as? WorkspaceFailure,
                            Self.isWorkspaceRootReplacement(failure)
                        {
                            self.invalidateWorkspaceAfterRootReplacement(root)
                        } else {
                            self.error = error.localizedDescription
                            if self.showsDiff || self.repositorySupportsChanges {
                                self.changesError = error.localizedDescription
                                self.invalidateChanges(in: root)
                            }
                        }
                    }
                }
            }
            guard self.listingWorkerID == workerID else { return }
            self.listingWorker = nil
            self.isRefreshingFiles = self.pendingListingRefresh != nil
            if !self.isRefreshingFiles { self.refreshOpenHistoriesIfNeeded() }
        }
    }

    private func cancelListingRefresh() {
        listingWorker?.cancel()
        listingWorker = nil
        listingWorkerID = UUID()
        listingGeneration = UUID()
        pendingListingRefresh = nil
        activeFullListing = false
        isRefreshingFiles = false
    }

    private func invalidateComparison(in root: URL) {
        changesRevision = nil
        clearChangedFiles()
        gate.reset()
        invalidateComparisonWork()
        cancelRefinement()
        baseline = nil
        presentation = nil
        isPresentationStale = false
        invalidateReviews()
        if let path = selected, let previewWorkspace {
            previews.remove(workspace: previewWorkspace, path: path, comparison: true)
        }
    }

    private func invalidateChanges(in root: URL) {
        if showsDiff {
            invalidateComparison(in: root)
        } else {
            changesRevision = nil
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
        rootState = .requested(root)
        let message = WorkspaceFailure.workspaceRootChanged.localizedDescription
        changesError = message
        error = message
    }

    public func reload() {
        if case .requested(let url) = rootState {
            guard openingWorkspaceEpoch == nil else { return }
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
        gate.reset()
        baseline = nil
        refresh(immediate: true, selectedFileChanged: true)
    }
    public func close() { endWorkspaceSession() }

    private func endWorkspaceSession() {
        openingTask?.cancel()
        openingTask = nil
        monitoringRetry?.cancel()
        monitoringRetry = nil
        sideBySideWorker?.cancel()
        sideBySideWorker = nil
        sideBySideRequest = UUID()
        isPreparingSideBySide = false
        sideBySidePreparationError = nil
        comparisonWorker?.cancel()
        cancelRefinement()
        projectEpoch = UUID()
        openingWorkspaceEpoch = nil
        openingNeedsRescan = false
        openingHasContentChanges = false
        rootState = .closed
        branchLabel = L10n.text("Local folder")
        error = nil
        invalidateReviews()
        navigation = nil
        hunkCursor = 0
        isUpdating = false
        rootMissingRetryCount = 0
        baseline = nil
        changesRevision = nil
        presentation = nil
        isPresentationStale = false
        selected = nil
        files = []
        clearChangedFiles()
        changesError = nil
        setGitLogPresented(false)
        repositorySupportsChanges = false
        releaseVideoPreview()
        filePreview = .none
        fileTree = .empty
        fileTreeRevision = UUID()
        fileListingWarning = nil
        bindPreviewWorkspace(nil)
        for lease in repositoryLeases { lease.cancel() }
        repositoryLeases = []
        for lease in repositoryFileLeases.values { lease.cancel() }
        repositoryFileLeases = [:]
        setFileHistoryPresented(false)
        resetFileHistory()
        historyRefreshRequested = false
        cancelListingRefresh()
        publishedFileTree = nil
        userRefreshRequested = false
        gate.reset()
        refreshRequested = false
        supersedeWorker()
        selectedObservation = UUID()
        lease?.cancel()
        lease = nil
        monitoringAvailable = false
    }
}
