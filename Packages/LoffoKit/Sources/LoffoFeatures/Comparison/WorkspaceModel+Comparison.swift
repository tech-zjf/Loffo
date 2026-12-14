import Foundation
import LoffoDomain

extension WorkspaceModel {
    func stagingRowForOpening(path: Data) -> StagingRow.ID? {
        if focusesSideEditor, case .index(let id) = focusedPane.destination?.kind {
            return staging.rows.preferredRow(path: path, group: id.group)
        }
        return staging.rowForOpening(path: path)
    }

    var comparisonScope: StagingGroup? {
        guard staging.active else { return nil }
        return staging.preferredGroup?.scope == .unstaged ? .unstaged : .staged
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

    func prepareSideBySideProjection() {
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

    func scheduleDiffRefinement(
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
    func publishValidatedRefinement(path: String, cacheGeneration: PreviewCacheGeneration) {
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

    public var isInitialComparison: Bool { baseline?.revision?.hasPrefix("unborn:") == true }
    public func navigateHunk(_ delta: Int) {
        if focusedPane.route == .tab {
            (focusesSideEditor ? companionPane : primaryPane).navigateHunk(delta)
            return
        }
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
        if focusedPane.route == .tab {
            (focusesSideEditor ? companionPane : primaryPane).navigate(to: line)
        } else {
            documentSession.setNavigation(CodeNavigation(line: line))
        }
    }

    public var canReview: Bool {
        guard let selected, let change = repositoryChangesSession.file(atPath: selected) else { return false }
        return !focusesSideEditor && !graphVisible(side: false) && !showingHistoricalPatch && !staging.active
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
            && change.changeKind != .conflicted && !change.hasModeChange && !change.hasUnsupportedGitType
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

}
