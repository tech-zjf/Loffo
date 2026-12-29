import Foundation
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing

extension WorkspaceModel {
    enum SelectedRefreshReason {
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

    func enqueueSelectedRefresh(immediate: Bool = false, reason: SelectedRefreshReason) {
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

    func startSelectedRefreshIfNeeded(immediate: Bool = false) {
        selectedRefreshSession.startIfNeeded(
            immediate: immediate,
            isEnabled: { [weak self] in self?.staging.active == false && self?.parkedPrimary == false },
            isVisible: { [weak self] in self?.visible == true },
            generation: { [weak self] in self?.documentSession.currentRefreshGeneration ?? UUID() },
            validation: { [weak self] in self?.comparisonValidation ?? UUID() },
            setWorking: { [weak self] in self?.isUpdating = $0 },
            cancelActiveRead: { [weak self] in self?.fileLoadSession.cancelActiveRead() },
            run: { [weak self] in await self?.updateSelected() })
    }

    func invalidateComparisonWork() {
        comparisonSession.invalidate()
    }

    func cancelRefinement() {
        refinementWorker?.cancel()
        refinementWorker = nil
        diffRefinement = nil
    }

    func supersedeWorker() {
        selectedRefreshSession.supersede { [weak self] in self?.fileLoadSession.cancelActiveRead() }
    }

    func updateSelected() async {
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
            if comparison,
                PreviewMediaKind.classify(path: selected) == .image
            {
                let imageComparator = workspace
                releaseVideoPreview()
                if case .imageComparison = filePreview {
                    // Keep existing comparison visible while revalidating.
                } else {
                    documentSession.setPreview(.loading(.image))
                }
                let beforeInfo: (observation: ImageAssetObservation?, label: String, revision: String)
                if checkpointSession.activeCheckpoint != nil {
                    beforeInfo = try await traceWorkspaceStage("selectedMediaLoad") {
                        try await checkpointSession.baselineImage(for: selected, in: root)
                    }
                } else {
                    beforeInfo = try await traceWorkspaceStage("selectedMediaLoad") {
                        try await imageComparator.baselineImageObservation(
                            in: root, path: selected, revision: changesRevision)
                    }
                }
                guard documentSession.publicationIntent == intent,
                    documentSession.currentRefreshGeneration == generation,
                    comparisonValidation == validation
                else { return }
                if changesRevision != nil, changesRevision != beforeInfo.revision {
                    if !listingSession.isRunning || (!visible && listingSession.pendingIsNonImmediate == true)
                    {
                        refreshFiles(immediate: true)
                    }
                    return
                }
                let afterObs: ImageAssetObservation?
                if isDeleted {
                    afterObs = nil
                } else {
                    afterObs = try await imageComparator.workingImageObservation(
                        in: root, path: selected, allowMissing: true, expectedRootIdentity: rootIdentity)
                }
                guard documentSession.publicationIntent == intent,
                    documentSession.currentRefreshGeneration == generation,
                    comparisonValidation == validation
                else { return }
                let contentToken = Self.stableContentToken(
                    beforeSHA: beforeInfo.observation?.sha256Hex,
                    afterSHA: afterObs?.sha256Hex)
                let stamp = PresentationStamp(
                    intent: intent, contentVersion: contentToken, refinement: 1)
                _ = documentSession.acceptPublication(stamp)
                comparisonSession.selectBaseline(revision: beforeInfo.revision)
                baselineLabel = beforeInfo.label
                documentSession.setPresentation(nil)
                documentSession.setPreview(
                    .imageComparison(
                        ImageComparisonPreview(
                            before: beforeInfo.observation,
                            after: afterObs,
                            baselineLabel: beforeInfo.label,
                            revision: beforeInfo.revision)))
                if let afterObs {
                    previews.insertImage(
                        afterObs.preview, workspace: previewWorkspace, path: selected,
                        generation: cacheGeneration)
                }
                error = nil
                documentSession.setStale(false)
                confirmComparison(
                    path: selected, head: beforeInfo.revision,
                    content: contentToken, generation: generation)
                return
            }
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
                    if checkpointSession.activeCheckpoint == nil {
                        try await workspace.validateComparison(in: root, path: selected)
                    }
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
                let checkpointLoader: (@Sendable () async throws -> ComparisonInput)? =
                    if checkpointSession.activeCheckpoint != nil {
                        { [checkpointSession] in
                            try await checkpointSession.baseline(
                                for: selected, workingText: snapshot.text, in: root)
                        }
                    } else {
                        nil
                    }
                let baselineLoad = try await traceWorkspaceStage("comparisonBaselineLoad") {
                    try await comparisonSession.loadBaseline(
                        root: root, path: selected, workingText: snapshot.text,
                        changesRevision: changesRevision, openedWorkspace: previewWorkspace,
                        cacheGeneration: cacheGeneration,
                        checkpointBaseline: checkpointLoader,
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
                let currentOptions = diffOptions
                let result = try await traceWorkspaceStage("comparisonDiff") {
                    try await comparisonSession.compare(
                        before: base.text, after: snapshot.text, options: currentOptions,
                        retaining: baselineLease,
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
                    let revisionStillValid: Bool
                    if let revision = base.revision {
                        if let activeCheckpoint = checkpointSession.activeCheckpoint {
                            revisionStillValid = activeCheckpoint.revisionToken == revision
                        } else {
                            revisionStillValid = try await workspace.validateComparisonRevision(
                                in: root, path: selected, revision: revision)
                        }
                    } else {
                        revisionStillValid = false
                    }
                    guard revisionStillValid, comparisonCanContinue() else { return }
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

    func confirmComparison(path: String, head: String?, content: UInt64, generation: UUID) {
        comparisonSession.confirm(generation: generation)
        repositoryChangesSession.reconcileReview(path: path, head: head, content: content)
    }

    func releaseVideoPreview() {
        guard case .video(let playback) = filePreview else { return }
        documentSession.setPreview(.none)
        playback.close()
    }

    func scheduleReadingRefinement(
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

    func cachePresentation(
        path: String, version: UInt64, generation: PreviewCacheGeneration
    ) {
        guard let presentation, let previewWorkspace else { return }
        let revision = showsDiff ? baseline?.revision : nil
        guard !showsDiff || revision != nil else { return }
        previews.insert(
            presentation, workspace: previewWorkspace, path: path, comparison: showsDiff,
            comparisonRevision: revision, expanded: showsDiff && expandsContext,
            sideBySide: showsDiff && presentation.sideBySide != nil, options: diffOptions,
            version: version,
            refinement: documentSession.acceptedPublication?.refinement ?? 0, generation: generation)
    }

    func cachedPresentation(path: String) -> CodePresentation? {
        guard let previewWorkspace, !showsDiff || (changesError == nil && changesRevision != nil)
        else { return nil }
        return previews.value(
            workspace: previewWorkspace, path: path, comparison: showsDiff,
            comparisonRevision: showsDiff ? changesRevision : nil, expanded: showsDiff && expandsContext,
            sideBySide: showsDiff && sideBySideEnabled, options: diffOptions)
    }

    func bindPreviewWorkspace(_ next: OpenedWorkspaceRoot?) {
        guard previewWorkspace != next else { return }
        if let released = previewWorkspace, previews.release(workspace: released) {
            let reader = workspace
            Task { await reader.releaseSearchCache(for: released.url) }
        }
        previewWorkspace = next
        if let next { previews.acquire(workspace: next) }
    }

    public var hunkCount: Int { presentation?.hunkStarts.count ?? 0 }

    private static func stableContentToken(beforeSHA: String?, afterSHA: String?) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(beforeSHA ?? "-"):\(afterSHA ?? "-")".utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return max(1, hash)
    }
}
