import Foundation
import LoffoDomain

extension WorkspaceModel {
    public func setGitLogPresented(_ presented: Bool) {
        if presented && historyTab == .closed { graphOnSide = focusesSideEditor && hasSideGroup }
        let tab: HistoryTab = presented ? .active : .closed
        let resumesGraph = historyTab == .background
        guard historyTab != tab, !presented || showsDiff || resumesGraph else { return }
        let wasOnSide = graphOnSide
        historyTab = tab
        if !presented && graphOnSide {
            graphOnSide = false
            if !hasSideGroup { sideLeads = false }
        }
        focusesSideEditor = wasOnSide && (presented || sideTabs.active != nil)
        if !presented {
            inspectedGraphCommit = nil
            inspectedParent = nil
        }
        syncPrimaryVisibility()
        if presented {
            loadRepositoryHistory(reset: true, revalidate: resumesGraph && !repositoryHistory.isEmpty)
        } else {
            resetRepositoryHistory()
            guard !wasOnSide, !promoteCompanionIfNeeded() else { return }
            if !staging.active, selected == nil, let active = tabs.active,
                active.kind == .source || active.kind == .changes
            {
                openEditor(active)
            }
        }
    }

    func placeGraph(toSide side: Bool) {
        let movesIntoExistingSide = side && !graphOnSide && hasSideGroup
        graphOnSide = side
        if !hasSideGroup { sideLeads = false }
        if !isGitLogPresented { setGitLogPresented(true) }
        if movesIntoExistingSide, promoteCompanionIfNeeded() { return }
        syncPrimaryVisibility()
        focusesSideEditor = side
    }

    func showDocumentTab(side: Bool = false) {
        guard graphVisible(side: side) else { return }
        historyTab = .background
        repositoryHistorySession.suspend()
        syncPrimaryVisibility()
    }

    /// A graph obscures its own document only. Keep repository monitoring but suspend
    /// file subscriptions and invalidate late publications until that document returns.
    func syncPrimaryVisibility() {
        let hidden = graphVisible(side: false)
        guard hidden != parkedPrimary else { return }
        parkedPrimary = hidden
        if hidden {
            observationSession.clearSelectedFile()
            supersedeWorker()
            cancelRefinement()
            sideBySideSession.cancel()
            documentSession.invalidateRefresh()
            displayedColumns.removeAll()
            releaseVideoPreview()
            isUpdating = false
            staging.setVisible(false)
        } else {
            staging.setVisible(visible)
            if let root, let selected {
                observeSelection(in: root, path: selected)
                refresh(immediate: visible)
            } else if !staging.active, let active = tabs.active,
                active.kind == .changes || active.kind == .source
            {
                openEditor(active)
            }
        }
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

    static func validateTextChange(_ selectedChange: ProjectFile?) throws {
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
            if let changesError { throw WorkspaceFailure.unavailable(changesError) }
            let change = repositoryChangesSession.file(atPath: destination.path)
            try Self.validateTextChange(change)
            guard let generation = previews.generation(for: opened) else { throw CancellationError() }
            let snapshot = try await fileLoadSession.sibling().readText(
                root: opened.url, path: destination.path, allowMissing: change?.changeKind == .deleted,
                expectedRootIdentity: opened.identity)
            try snapshot.content.validateComparisonLineEndings()
            let checkpointLoader: (@Sendable () async throws -> ComparisonInput)? =
                if checkpointSession.activeCheckpoint != nil {
                    { [checkpointSession] in
                        try await checkpointSession.baseline(
                            for: destination.path, workingText: snapshot.text, in: opened.url)
                    }
                } else {
                    nil
                }
            let baseline = try await comparisonSession.loadBaseline(
                root: opened.url, path: destination.path,
                workingText: snapshot.text, changesRevision: changesRevision, openedWorkspace: opened,
                cacheGeneration: generation,
                checkpointBaseline: checkpointLoader,
                isCurrent: { !Task.isCancelled && self.projectEpoch == epoch })
            lease = baseline.lease
            input = ComparisonInput(
                baseline: baseline.snapshot.content, after: snapshot.text, label: baseline.snapshot.label,
                revision: baseline.snapshot.revision)
        case .index(let id):
            input = try await staging.comparisonForTab(id, in: opened)
        default: throw CancellationError()
        }
        try Task.checkCancellation()
        let currentOptions = diffOptions
        let result = try await diff.compare(
            before: input.before, after: input.after, options: currentOptions)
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

    func openEditor(
        _ destination: EditorDestination,
        toSide: Bool = false,
        initialNavigation: CodeNavigation? = nil
    ) {
        if toSide {
            showDocumentTab(side: true)
            if let initialNavigation {
                companionPane.setPendingInitialNavigation(initialNavigation, for: destination)
            }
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
                select(destination.path, initialNavigation: initialNavigation)
            } else if let initialNavigation {
                documentSession.setNavigation(initialNavigation)
            }
        case .patch, .index:
            if staging.active { setComparisonScope(nil) }
            detachSelectedDocument()
            if let initialNavigation {
                primaryPane.setPendingInitialNavigation(initialNavigation, for: destination)
            }
            tabs.open(destination)
        }
    }

    func closeEditor(_ destination: EditorDestination, side: Bool) {
        if side {
            sideTabs.close(destination)
            if sideTabs.active == nil {
                if graphOnSide && historyTab == .background { setGitLogPresented(true) }
                if !hasSideGroup {
                    sideLeads = false
                    focusesSideEditor = false
                }
            }
            return
        }
        let wasActive = tabs.active == destination
        tabs.close(destination)
        guard wasActive else { return }
        detachSelectedDocument()
        if graphVisible(side: false) || staging.active { return }
        if let next = tabs.active {
            openEditor(next)
        } else if !graphOnSide, historyTab == .background {
            setGitLogPresented(true)
        } else {
            promoteCompanionIfNeeded()
        }
    }

    /// Moving and closing a last tab use the same fallback. Keep the surviving group's order,
    /// reading sessions and graph selection together rather than rebuilding it from a single path.
    @discardableResult private func promoteCompanionIfNeeded() -> Bool {
        guard tabs.active == nil, !staging.active, graphOnSide || historyTab == .closed,
            hasSideGroup
        else { return false }
        tabs = sideTabs
        sideTabs = EditorTabs()
        graphOnSide = false
        sideLeads = false
        focusesSideEditor = false
        syncPrimaryVisibility()
        if !isGitLogPresented, let active = tabs.active { openEditor(active) }
        return true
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

    func detachSelectedDocument() {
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

}
