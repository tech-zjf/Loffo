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
            if checkpointSession.isComparingCheckpoint {
                checkpointSession.setComparingCheckpoint(false)
            }
            if checkpointSession.isComparingBranchBase {
                checkpointSession.setComparingBranchBase(false)
            }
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
        let wasCustomBaseline =
            checkpointSession.isComparingCheckpoint || checkpointSession.isComparingBranchBase
        if checkpointSession.isComparingCheckpoint {
            checkpointSession.setComparingCheckpoint(false)
        }
        if checkpointSession.isComparingBranchBase {
            checkpointSession.setComparingBranchBase(false)
        }
        if staging.active {
            showDocumentTab()
            staging.close()
        } else if !wasCustomBaseline {
            return
        }
        if wasCustomBaseline {
            applyScopeSwitchRefresh()
        } else {
            refresh(immediate: true)
        }
    }

    public func pinWorkingTreeCheckpoint() {
        guard let opened = previewWorkspace, repositorySupportsChanges, checkpointSession.isAvailable else {
            return
        }
        if !showsDiff {
            setDiff(true)
        }
        if staging.active {
            showDocumentTab()
            staging.close()
        }
        let epoch = projectEpoch
        if let rawChanges = latestRawGitChanges, !rawChanges.isLimited {
            checkpointSession.pin(
                in: opened,
                gitChanges: rawChanges,
                validateCurrent: { [weak self] in self?.projectEpoch == epoch },
                onActivated: { [weak self] in self?.applyScopeSwitchRefresh() })
        } else {
            Task { @MainActor [weak self] in
                guard let self, let root = self.root else { return }
                do {
                    let fresh = try await self.workspace.changes(in: root)
                    guard self.projectEpoch == epoch, !fresh.isLimited else { return }
                    self.latestRawGitChanges = fresh
                    self.checkpointSession.pin(
                        in: opened,
                        gitChanges: fresh,
                        validateCurrent: { [weak self] in self?.projectEpoch == epoch },
                        onActivated: { [weak self] in self?.applyScopeSwitchRefresh() })
                } catch is CancellationError {
                    return
                } catch {
                    guard self.projectEpoch == epoch else { return }
                    self.repositoryChangesSession.setError(error.localizedDescription)
                }
            }
        }
    }

    public func setCheckpointComparisonActive(_ enabled: Bool) {
        guard checkpointSession.checkpoint != nil else { return }
        if !showsDiff && enabled { setDiff(true) }
        if enabled && staging.active {
            showDocumentTab()
            staging.close()
        }
        let previousToken = checkpointSession.activeRevisionToken
        checkpointSession.setComparingCheckpoint(enabled)
        guard checkpointSession.activeRevisionToken != previousToken else { return }
        applyScopeSwitchRefresh()
    }

    public func selectWorkingTreeCheckpoint(id: UUID) {
        guard checkpointSession.checkpoints.contains(where: { $0.id == id }) else { return }
        if !showsDiff { setDiff(true) }
        if staging.active {
            showDocumentTab()
            staging.close()
        }
        let previousToken = checkpointSession.activeRevisionToken
        guard checkpointSession.selectCheckpoint(id: id),
            checkpointSession.activeRevisionToken != previousToken
        else { return }
        applyScopeSwitchRefresh()
    }

    public func setBranchBaseComparisonActive(_ enabled: Bool) {
        guard checkpointSession.availableBranchBase != nil || !enabled else { return }
        if !showsDiff && enabled { setDiff(true) }
        if enabled && staging.active {
            showDocumentTab()
            staging.close()
        }
        let previousToken = checkpointSession.activeRevisionToken
        checkpointSession.setComparingBranchBase(enabled)
        guard checkpointSession.activeRevisionToken != previousToken else { return }
        applyScopeSwitchRefresh()
    }

    public func clearWorkingTreeCheckpoint() {
        let wasComparing = checkpointSession.isComparingCheckpoint
        checkpointSession.clear()
        if wasComparing {
            applyScopeSwitchRefresh()
        }
    }

    private func applyScopeSwitchRefresh() {
        supersedeWorker()
        invalidateComparisonWork()
        cancelRefinement()
        sideBySideSession.cancel()
        documentSession.resetPublication()
        comparisonSession.clearBaseline()
        documentSession.setPresentation(nil)
        documentSession.setPreview(.none)
        repositoryChangesSession.invalidateReviews()
        if hasVisibleComparisonTab { comparisonTabRevision = UUID() }
        refreshFiles(immediate: true)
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
        // Live FSEvents keeps publishedChanges and fileTree fresh; only re-scan when we do not
        // yet have a verified snapshot or repository monitoring is unavailable.
        let hasFreshSnapshot =
            observationSession.isRepositoryMonitoringAvailable
            && publishedChanges != nil
            && changesError == nil
            && !listingSession.hasPendingWork
        if !hasFreshSnapshot {
            refreshFiles(immediate: true)
        }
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
        documentSession.setNavigation(
            CodeNavigation.hunk(index: hunkCursor, unifiedRow: starts[hunkCursor]))
    }

    public func navigateToLine(_ line: Int) {
        applyFocusedNavigation(CodeNavigation(line: line))
    }

    public func navigateToSourceLine(_ oneBasedLine: Int, preferBefore: Bool = false) {
        applyFocusedNavigation(
            CodeNavigation.sourceLine(oneBasedLine, preferBefore: preferBefore))
    }

    func applyFocusedNavigation(_ target: CodeNavigation) {
        switch focusedPane.route {
        case .tab:
            (focusesSideEditor ? companionPane : primaryPane).applyNavigation(target)
        case .staging:
            staging.applyNavigation(target)
        case .workspace:
            documentSession.setNavigation(target)
        case .graph:
            break
        }
    }

    public var canReview: Bool {
        guard let selected, let change = repositoryChangesSession.file(atPath: selected) else { return false }
        let isReviewablePayload: Bool =
            if case .imageComparison = filePreview {
                true
            } else {
                presentation?.diff?.isCoarse == false
            }
        return !focusesSideEditor && !graphVisible(side: false) && !showingHistoricalPatch && !staging.active
            && showsDiff
            && !ignoresWhitespace
            && displayReadyForReview
            && monitoringAvailable && !isUpdating
            && !selectedRefreshSession.isPending
            && !listingSession.hasPendingWork
            && error == nil
            && !isRefreshingFiles && changesError == nil
            && confirmedComparisonGeneration == documentSession.currentRefreshGeneration
            && baseline?.revision == changesRevision
            && isReviewablePayload
            && change.changeKind != .conflicted && !change.hasModeChange && !change.hasUnsupportedGitType
    }

    public static let maximumUnreviewedExportBytes = 128 * 1_024

    /// Builds a bounded multi-file Markdown prompt of all currently unreviewed changed text files
    /// for cross-checking in an external AI coding agent.
    public func buildUnreviewedDiffsPrompt(
        projectName: String?
    ) async -> (prompt: String, includedCount: Int, totalUnreviewed: Int)? {
        guard let opened = previewWorkspace else { return nil }
        let unreviewed = changedFiles.filter { file in
            !isReviewed(file.path)
                && file.changeKind != .conflicted
                && !file.hasModeChange
                && !file.hasUnsupportedGitType
                && PreviewMediaKind.classify(path: file.path) == nil
        }
        guard !unreviewed.isEmpty else { return nil }
        guard let cacheGen = previews.generation(for: opened) else { return nil }
        let epoch = projectEpoch
        let currentOptions = diffOptions
        let currentChangesRev = changesRevision
        let usingCustomBaseline = checkpointSession.hasActiveCustomBaseline
        let scopeTitle = checkpointSession.scopeDisplayLabel ?? baselineLabel

        var entries: [(path: String, changeKind: FileChangeKind?, patch: String)] = []
        var omittedForBudget: [String] = []
        var skippedUnsupported: [String] = []
        var accumulatedBytes = 0

        for file in unreviewed {
            guard !Task.isCancelled, projectEpoch == epoch else { return nil }
            if accumulatedBytes >= Self.maximumUnreviewedExportBytes {
                omittedForBudget.append(file.path)
                continue
            }
            let allowMissing = file.changeKind == .deleted
            let snapshot: TextSnapshot
            do {
                snapshot = try await fileLoadSession.sibling().readText(
                    root: opened.url, path: file.path, allowMissing: allowMissing,
                    expectedRootIdentity: opened.identity)
            } catch is CancellationError {
                return nil
            } catch {
                skippedUnsupported.append(file.path)
                continue
            }
            guard !snapshot.content.containsCarriageReturn else {
                skippedUnsupported.append(file.path)
                continue
            }

            let beforeText: String
            do {
                if usingCustomBaseline {
                    let input = try await checkpointSession.baseline(
                        for: file.path, workingText: snapshot.text, in: opened.url)
                    beforeText = input.before
                } else {
                    let loaded = try await comparisonSession.loadBaseline(
                        root: opened.url, path: file.path, workingText: snapshot.text,
                        changesRevision: currentChangesRev, openedWorkspace: opened,
                        cacheGeneration: cacheGen,
                        isCurrent: { !Task.isCancelled && self.projectEpoch == epoch })
                    defer { withExtendedLifetime(loaded.lease) {} }
                    guard !Task.isCancelled && projectEpoch == epoch else { return nil }
                    beforeText = loaded.snapshot.text
                }
            } catch is CancellationError {
                return nil
            } catch {
                skippedUnsupported.append(file.path)
                continue
            }

            let patch: String
            do {
                let diffResult = try await diff.compare(
                    before: beforeText, after: snapshot.text, options: currentOptions)
                let projectionCost = max(65_536, diffResult.lines.count * 128)
                patch = try await projectionWork.run(bytes: projectionCost) {
                    let unified = try UnifiedProjection.cancellable(result: diffResult, expanded: false)
                    var patchLines: [String] = []
                    patchLines.reserveCapacity(unified.rows.count)
                    for row in unified.rows {
                        if let heading = row.heading {
                            patchLines.append(heading)
                        } else if let line = row.line {
                            let prefix =
                                switch line.kind {
                                case .added: "+ "
                                case .removed: "- "
                                case .context: "  "
                                }
                            let body =
                                line.text.last?.isNewline == true
                                ? String(line.text.dropLast()) : line.text
                            patchLines.append(prefix + body)
                        }
                    }
                    return patchLines.joined(separator: "\n")
                }
            } catch is CancellationError {
                return nil
            } catch {
                skippedUnsupported.append(file.path)
                continue
            }

            guard !patch.isEmpty else { continue }
            if !entries.isEmpty
                && accumulatedBytes + patch.utf8.count > Self.maximumUnreviewedExportBytes
            {
                omittedForBudget.append(file.path)
                continue
            }
            let remainingBudget = max(0, Self.maximumUnreviewedExportBytes - accumulatedBytes)
            let cappedPatch = AIContextFormatter.truncateUTF8(patch, maxBytes: remainingBudget)
            entries.append((path: file.path, changeKind: file.changeKind, patch: cappedPatch))
            accumulatedBytes += cappedPatch.utf8.count
        }

        guard !entries.isEmpty else { return nil }
        let formatted = AIContextFormatter.formatUnreviewedDiffsPrompt(
            entries: entries,
            omittedPaths: omittedForBudget,
            skippedUnsupportedPaths: skippedUnsupported,
            projectName: projectName,
            branch: branchLabel,
            scopeLabel: scopeTitle)
        return (formatted, entries.count, unreviewed.count)
    }
    public func markReviewed() {
        guard canReview, let selected, let head = changesRevision,
            let content = documentSession.acceptedPublication?.contentVersion
        else { return }
        repositoryChangesSession.markReviewed(path: selected, head: head, content: content)
    }

    public func unmarkReviewed() {
        guard let selected else { return }
        repositoryChangesSession.removeReview(for: selected)
    }

    public func toggleReviewed() {
        if reviewed {
            unmarkReviewed()
        } else {
            markReviewed()
        }
    }

    public func setExpandsContext(_ enabled: Bool) {
        guard expandsContext != enabled else { return }
        expandsContext = enabled
        documentSession.resetPublication()
        refresh()
    }

    public func toggleContext() {
        setExpandsContext(!expandsContext)
    }

    public func setIgnoreWhitespace(_ enabled: Bool) {
        guard ignoresWhitespace != enabled else { return }
        ignoresWhitespace = enabled
        staging.setDiffOptions(diffOptions)
        comparisonTabRevision = UUID()
        documentSession.resetPublication()
        invalidateComparisonWork()
        cancelRefinement()
        documentSession.setPresentation(selected.flatMap { cachedPresentation(path: $0) })
        refresh(immediate: true)
    }

    public func toggleIgnoreWhitespace() {
        setIgnoreWhitespace(!ignoresWhitespace)
    }

    /// Human-readable column titles for Side-by-Side diff headers so developers always know
    /// which revision or snapshot is on the left vs. right.
    var sideBySideColumnTitles: (before: String, after: String) {
        if staging.active {
            if staging.preferredGroup == .staged {
                return (
                    L10n.format("Before · %@", "HEAD"),
                    L10n.text("After · Staged")
                )
            }
            return (
                L10n.text("Before · Staged"),
                L10n.text("After · Working Tree")
            )
        }
        if let customBeforeTitle = checkpointSession.beforeColumnTitle {
            return (
                customBeforeTitle,
                L10n.text("After · Working Tree")
            )
        }
        if baseline != nil {
            let shortLabel = baselineLabel == "HEAD" ? "HEAD" : "HEAD (\(baselineLabel))"
            return (
                L10n.format("Before · %@", shortLabel),
                L10n.text("After · Working Tree")
            )
        }
        return (L10n.text("Before"), L10n.text("After"))
    }

}
