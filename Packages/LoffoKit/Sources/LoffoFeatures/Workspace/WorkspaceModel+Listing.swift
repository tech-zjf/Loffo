import Foundation
import LoffoDomain
import LoffoProcessing

extension WorkspaceModel {
    public func refreshFiles(immediate: Bool = false) {
        enqueueListingRefresh(immediate: immediate, initialListing: nil)
    }

    func bindRepositoryFiles(_ files: [URL]) {
        observationSession.bindRepositoryFiles(
            files, onChange: { [weak self] change in self?.workspaceChanged(change) },
            onStatusChange: { [weak self] in self?.updateMonitoringStatus() })
        updateMonitoringStatus()
    }

    func bindStableRepositoryFiles(in root: URL, epoch: UUID, generation: UUID) async throws -> Bool {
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

    func clearChangedFiles() {
        repositoryChangesSession.invalidateSnapshot()
    }

    func publishFileTree(_ snapshot: FileTreeSnapshot) {
        let treeChanged = fileTreeSession.publish(snapshot)
        if treeChanged {
            files = snapshot.listing.files
            fileTree = snapshot.nodes
            fileTreeRevision = fileTreeSession.revision
        }
    }

    static func affectsNestedProject(_ change: WorkspaceChange, project: URL, ancestor: URL) -> Bool {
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

    func workspaceChanged(_ change: WorkspaceChange) {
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
            reviewNotesSession.markStale(forPath: relative)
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

    func shouldRestartInitialListing(after epoch: UUID) -> Bool {
        openSession.shouldRestartInitialListing(
            for: projectEpoch, after: epoch, currentGeneration: listingSession.generation)
    }

    func invalidateRepositoryState() {
        repositoryChangesSession.invalidateReviews()
        if let previewWorkspace { previews.fileHistories.remove(workspace: previewWorkspace) }
        historyRefreshRequested = isFileHistoryPresented || isGitLogPresented
        if isFileHistoryPresented { resetFileHistory() }
        if isGitLogPresented { resetRepositoryHistory() }
    }

    func refreshOpenHistoriesIfNeeded() {
        guard visible, historyRefreshRequested, let root else { return }
        historyRefreshRequested = false
        if isFileHistoryPresented, let selected = focusedDocumentPath {
            refreshHistory(in: root, path: selected, allowCache: false)
        }
        if isGitLogPresented { loadRepositoryHistory(reset: true) }
    }

    static func isRepositoryPolicyPath(_ path: String) -> Bool {
        path.unicodeScalars.split(separator: "/").contains {
            switch String($0) {
            case ".git", ".gitignore", ".gitattributes", ".gitmodules": true
            default: false
            }
        }
    }

    func enqueueListingRefresh(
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

    func startListingRefreshIfNeeded() {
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
                    self.staging.refresh(explicit: request.immediate && !self.parkedPrimary)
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
                                } : "Local folder")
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
                                let (rawChanges, _) = try await self.traceWorkspaceStage(
                                    "refreshChangesScan"
                                ) {
                                    try await self.scanChanges(in: root, previous: self.latestRawGitChanges)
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
                                self.latestRawGitChanges = rawChanges
                                if fullListing
                                    || self.checkpointSession.availableBranchBase?.headRevision
                                        != rawChanges.revision
                                {
                                    let resolvedBase: BranchBaseTarget?
                                    do {
                                        resolvedBase = try await self.workspace.resolveBranchBase(
                                            in: root)
                                    } catch is CancellationError {
                                        throw CancellationError()
                                    } catch {
                                        resolvedBase = nil
                                    }
                                    guard self.projectEpoch == epoch,
                                        self.listingSession.generation == generation
                                    else { continue }
                                    self.checkpointSession.updateAvailableBranchBase(resolvedBase)
                                }
                                if rawChanges.isLimited {
                                    self.repositoryChangesSession.setError(
                                        L10n.text("The changed-file listing is incomplete."))
                                    self.invalidateChanges(in: root)
                                    if initialListing == nil || self.showsDiff {
                                        self.refresh(immediate: userRequested)
                                    }
                                    self.fileListingWarning = self.warning(for: listing)
                                    continue
                                }
                                let changes: FileListing
                                if let opened = self.previewWorkspace,
                                    self.checkpointSession.hasActiveCustomBaseline
                                {
                                    changes = try await self.checkpointSession.projectIncrementalChanges(
                                        from: rawChanges, in: opened)
                                    guard self.projectEpoch == epoch,
                                        self.listingSession.generation == generation
                                    else { continue }
                                } else {
                                    changes = rawChanges
                                }
                                let changedListing =
                                    changes === self.publishedChanges
                                    ? false
                                    : (try !changes.containsSameFiles(
                                        as: self.publishedChanges?.files ?? []))

                                let previousGitHead = self.latestGitHeadRevision
                                self.latestGitHeadRevision = rawChanges.revision
                                if self.isFileHistoryPresented, !self.historyRefreshRequested,
                                    let previous = previousGitHead, previous != rawChanges.revision,
                                    let path = self.focusedDocumentPath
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
                                let previousHead = self.repositoryHistoryHead ?? previousGitHead
                                self.repositoryChangesSession.publish(changes, filesChanged: changedListing)
                                // All visible comparison readers must see the metadata for this scan,
                                // even for edits that leave the path list and HEAD unchanged.
                                if self.hasVisibleComparisonTab { self.comparisonTabRevision = UUID() }
                                if self.isGitLogPresented, !self.historyRefreshRequested,
                                    (previousHead != nil && previousHead != rawChanges.revision)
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
                            self.checkpointSession.updateAvailableBranchBase(nil)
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

    func cancelListingRefresh() {
        listingSession.cancel()
        isRefreshingFiles = false
    }

    func invalidateComparison(in root: URL) {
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

    func invalidateChanges(in root: URL) {
        if hasVisibleComparisonTab { comparisonTabRevision = UUID() }
        if showsDiff {
            invalidateComparison(in: root)
        } else {
            clearChangedFiles()
        }
    }

    static func isWorkspaceRootReplacement(_ failure: WorkspaceFailure) -> Bool {
        switch failure {
        case .workspaceRootChanged, .workspaceRootChangedWhileOpening: true
        default: false
        }
    }

    static func isWorkspaceRootReplacement(_ error: Error) -> Bool {
        guard let failure = error as? WorkspaceFailure else { return false }
        return isWorkspaceRootReplacement(failure)
    }

    func invalidateWorkspaceAfterRootReplacement(_ root: URL) {
        if let previewWorkspace { previews.invalidate(workspace: previewWorkspace) }
        endWorkspaceSession()
        rootSession.request(root)
        let message = WorkspaceFailure.workspaceRootChanged.localizedDescription
        repositoryChangesSession.setError(message)
        error = message
    }

}
