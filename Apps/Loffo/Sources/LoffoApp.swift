import AVKit
import AppKit
import LoffoDesignSystem
import LoffoDiff
import LoffoDocument
import LoffoDomain
import LoffoEditorUI
import LoffoFeatures
import LoffoInfrastructure
import LoffoProcessing
import LoffoSyntax
import SwiftUI

@main struct LoffoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup(id: "workspace") {
            WindowRoot(services: delegate.services)
        }.defaultSize(width: 1280, height: 720)
            .windowStyle(.hiddenTitleBar)
            .commands {
                WorkspaceCommands(
                    recentProjects: delegate.services.recentProjects,
                    windowTracker: delegate.services.windowTracker)
            }

    }
}

@MainActor private final class Services {
    let workspace: LocalWorkspace
    let editorThemes: EditorThemeSettings
    let videoPreview: WorkspaceVideoPreviewProvider
    let windowTracker = OpenWindowTracker()
    let recentProjects = RecentProjectsStore()
    let reviewNotesStore = ReviewNotesStore()
    let syntax: SyntaxPool
    let markdown: MarkdownPreviewParser
    let diff: LineDiff
    let watcher = FileWatchHub()
    let readAdmission = WorkAdmission(maximumJobs: 4, maximumBytes: 4)
    let previewAdmission = WorkAdmission(
        maximumJobs: 1, maximumBytes: PDFPreviewLimits.maximumWorkingBytes)
    let baselineAdmission = WorkAdmission(maximumJobs: 8, maximumBytes: 64 * 1_024 * 1_024)
    let processingAdmission: WorkAdmission
    let thumbnailResidentAdmission = WorkAdmission(
        maximumJobs: 64, maximumBytes: ThumbnailDisplayStore.maximumResidentBytes)
    let navigationIndices: NavigationIndexStore
    let editorContentIndexCache: EditorContentIndexCache
    let thumbnailDisplay: ThumbnailDisplayStore
    let outlineProjectionCache: OutlineProjectionCache
    let retainedByteLedger = RetainedByteLedger(maximumEstimatedBytes: 32 * 1_024 * 1_024)
    let previews = PreviewCache(maximumEntries: 32, maximumBytes: 32 * 1_024 * 1_024)
    private var memoryPressure: (any DispatchSourceMemoryPressure)?
    var benchmarkWindowsOpened = false
    var initialCLIHandled = false
    init() {
        let admission = WorkAdmission()
        thumbnailDisplay = ThumbnailDisplayStore(
            admission: admission, residentAdmission: thumbnailResidentAdmission)
        processingAdmission = admission
        navigationIndices = NavigationIndexStore(admission: admission)
        editorContentIndexCache = EditorContentIndexCache(admission: admission)
        outlineProjectionCache = OutlineProjectionCache(admission: admission, extract: SyntaxOutline.extract)
        syntax = SyntaxPool(admission: admission)
        markdown = MarkdownPreviewParser(admission: admission)
        diff = LineDiff(admission: admission)
        // Use an installed executable directly; never invoke the CLT installer shim.
        let supplied = ProcessInfo.processInfo.environment["LOFFO_GIT_EXECUTABLE"]
        let candidates =
            supplied.map { [$0] } ?? [
                "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
                "/Library/Developer/CommandLineTools/usr/bin/git",
                "/opt/homebrew/bin/git", "/usr/local/bin/git",
            ]
        workspace = LocalWorkspace(
            gitCandidates: candidates.map { URL(fileURLWithPath: $0) },
            previewAdmission: previewAdmission,
            processingAdmission: admission,
            retainedBytes: retainedByteLedger)
        videoPreview = WorkspaceVideoPreviewProvider(workspace: workspace)
        editorThemes = EditorThemeSettings(workspace: workspace, admission: admission)
        let pressure = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in await self?.discardReconstructibleCaches() }
        }
        memoryPressure = pressure
        pressure.resume()
    }

    fileprivate func discardReconstructibleCaches() async {
        previews.removeAll()
        await editorContentIndexCache.discardAll()
        await outlineProjectionCache.discardAll()
        async let snapshots: Void = workspace.discardCachedSnapshots()
        async let tree: Void = syntax.discardCachedTrees()
        _ = await (snapshots, tree)
    }

    fileprivate func cycleResources() async -> [String: Int] {
        let retained = await retainedByteLedger.metrics
        return [
            "fileSubscriptions": watcher.subscriptionCount,
            "repositorySubscriptions": watcher.repositorySubscriptionCount,
            "processingJobs": await processingAdmission.activeJobs,
            "processingQueue": await processingAdmission.queuedJobs,
            "processingBytes": await processingAdmission.admittedBytes,
            "readJobs": await readAdmission.activeJobs,
            "baselineJobs": await baselineAdmission.activeJobs,
            "baselineBytes": await baselineAdmission.admittedBytes,
            "previewCacheBytes": previews.bytes,
            "revisionCacheBytes": previews.cachedRevisionBytes,
            "imagePreviewBytes": previews.imageBytes,
            "pdfPreviewBytes": previews.pdfBytes,
            "activeThumbnailBytes": thumbnailDisplay.decodedBytes,
            "activeThumbnailEntries": thumbnailDisplay.entryCount,
            "thumbnailResidentBytes": await thumbnailResidentAdmission.admittedBytes,
            "thumbnailResidentLeases": await thumbnailResidentAdmission.activeJobs,
            "editorIndexBytes": await editorContentIndexCache.cachedEstimatedBytes,
            "editorIndexEntries": await editorContentIndexCache.cachedEntryCount,
            "outlineProjectionBytes": await outlineProjectionCache.cachedEstimatedBytes,
            "outlineProjectionEntries": await outlineProjectionCache.cachedEntryCount,
            "retainedSnapshotBytes": retained.snapshotBytes,
            "retainedSnapshotLeases": retained.snapshotReservations,
            "retainedBaselineBytes": retained.baselineBytes,
            "retainedBaselineLeases": retained.baselineReservations,
            "retainedSearchIndexBytes": retained.searchIndexBytes,
            "retainedCheckpointBytes": retained.checkpointBytes,
            "retainedCheckpointLeases": retained.checkpointReservations,
            "retainedTextBytes": retained.estimatedBytes,
        ]
    }

    #if DEBUG
        fileprivate func cacheDiagnostics() async -> [String: Int] {
            let snapshotBytes = await workspace.diagnosticCachedBytes
            let treeCount = await syntax.diagnosticCachedTreeCount
            let syntaxBytes = await syntax.diagnosticCachedHighlightBytes
            let syntaxEntries = await syntax.diagnosticCachedHighlightEntries
            let admittedJobs = await processingAdmission.activeJobs
            let admittedBytes = await processingAdmission.admittedBytes
            let queuedJobs = await processingAdmission.queuedJobs
            let retained = await retainedByteLedger.metrics
            return [
                "previewBytes": previews.bytes + previews.imageBytes + previews.pdfBytes
                    + previews.cachedRevisionBytes,
                "revisionCacheBytes": previews.cachedRevisionBytes,
                "activeThumbnailBytes": thumbnailDisplay.decodedBytes,
                "activeThumbnailEntries": thumbnailDisplay.entryCount,
                "thumbnailResidentBytes": await thumbnailResidentAdmission.admittedBytes,
                "thumbnailResidentLeases": await thumbnailResidentAdmission.activeJobs,
                "editorIndexBytes": await editorContentIndexCache.cachedEstimatedBytes,
                "editorIndexEntries": await editorContentIndexCache.cachedEntryCount,
                "activeEditorIndexBuilds": await editorContentIndexCache.activeBuildCount,
                "outlineProjectionBytes": await outlineProjectionCache.cachedEstimatedBytes,
                "outlineProjectionEntries": await outlineProjectionCache.cachedEntryCount,
                "processingActiveJobs": admittedJobs, "processingAdmittedBytes": admittedBytes,
                "processingQueuedJobs": queuedJobs,
                "snapshotBytes": snapshotBytes, "syntaxTree": treeCount,
                "retainedSnapshotBytes": retained.snapshotBytes,
                "retainedSnapshotLeases": retained.snapshotReservations,
                "retainedBaselineBytes": retained.baselineBytes,
                "retainedBaselineLeases": retained.baselineReservations,
                "retainedCheckpointBytes": retained.checkpointBytes,
                "retainedCheckpointLeases": retained.checkpointReservations,
                "retainedTextBytes": retained.estimatedBytes,
                "syntaxProjectionBytes": syntaxBytes, "syntaxProjectionEntries": syntaxEntries,
            ]
        }
    #endif
}

@MainActor private final class WorkspaceVideoPreviewProvider: VideoPreviewProviding {
    private let workspace: LocalWorkspace

    init(workspace: LocalWorkspace) { self.workspace = workspace }

    func open(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VideoPreviewPlayback {
        let resource = try await workspace.openVideoAsset(
            in: root, path: path, expectedRootIdentity: expectedRootIdentity)
        do {
            let tracks = try await resource.asset.load(.tracks)
            guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else {
                throw VideoPreviewFailure.noVideoTrack
            }
            let naturalSize = try await videoTrack.load(.naturalSize)
            let transform = try await videoTrack.load(.preferredTransform)
            let frame = CGRect(origin: .zero, size: naturalSize).applying(transform).standardized
            guard
                VideoPreviewLimits.supportsFrame(
                    width: Double(abs(frame.width)), height: Double(abs(frame.height)))
            else { throw VideoPreviewFailure.dimensionsExceeded }

            let player = AVPlayer(playerItem: AVPlayerItem(asset: resource.asset))
            return VideoPreviewPlayback(
                releaseAsset: { [workspace, id = resource.id] in
                    await workspace.releaseVideoAsset(id)
                }, player: player)
        } catch {
            await workspace.releaseVideoAsset(resource.id)
            throw error
        }
    }
}

private struct WindowRoot: View {
    @Environment(\.openWindow) private var openWindow
    private let services: Services
    @StateObject private var model: WorkspaceModel
    init(services: Services) {
        self.services = services
        _model = StateObject(
            wrappedValue: WorkspaceModel(
                workspace: services.workspace, syntax: services.syntax, diff: services.diff,
                observer: services.watcher, previews: services.previews,
                videoPreviewProvider: services.videoPreview,
                appReadAdmission: services.readAdmission, baselineAdmission: services.baselineAdmission,
                retainedBytes: services.retainedByteLedger,
                processingAdmission: services.processingAdmission,
                navigationIndices: services.navigationIndices,
                editorContentIndexCache: services.editorContentIndexCache,
                outlineProjectionCache: services.outlineProjectionCache,
                thumbnailDisplay: services.thumbnailDisplay,
                editorThemes: services.editorThemes,
                recentProjects: BenchmarkProbe.enabled ? nil : services.recentProjects,
                reviewNotesStore: BenchmarkProbe.enabled ? nil : services.reviewNotesStore))
    }
    var body: some View {
        WorkspaceView(
            model: model, markdown: services.markdown, markdownSyntax: services.syntax,
            windowTracker: services.windowTracker,
            followsAppAppearance: !BenchmarkProbe.enabled
        ).background {
            if BenchmarkProbe.enabled { BenchmarkWindowBinding(model: model) }
        }.task { [services] in
            let open = openWindow
            services.windowTracker.fallbackSpawnWindow = { open(id: "workspace") }

            if let queued = services.windowTracker.dequeuePendingRequest() {
                await model.open(queued.projectURL)
                if queued.openInDiff { model.setDiff(true) }
                if let file = queued.relativeFile {
                    let nav = queued.line.flatMap { $0 >= 1 ? CodeNavigation.sourceLine($0) : nil }
                    model.select(file, initialNavigation: nav)
                }
                return
            }

            let args = ProcessInfo.processInfo.arguments
            if !services.benchmarkWindowsOpened, let count = BenchmarkProbe.requestedWindowCount {
                services.benchmarkWindowsOpened = true
                if BenchmarkProbe.requestsWindowCycles {
                    BenchmarkProbe.installWindowCycles(
                        open: { open(id: "workspace") },
                        resources: { await services.cycleResources() })
                }
                for _ in 1..<count { openWindow(id: "workspace") }
            }

            let benchmarkProject = BenchmarkProbe.register(model)
            #if DEBUG
                SmokeCapture.model = model
                SmokeCapture.simulateMemoryPressure = { [weak services] in
                    guard let services else { return [:] }
                    let before = await services.cacheDiagnostics()
                    await services.discardReconstructibleCaches()
                    let after = await services.cacheDiagnostics()
                    return ["before": before, "after": after]
                }
                if args.contains("--smoke-screenshot") { print("SMOKE args: \(args)") }
            #endif
            let cliTarget: WorkspaceLaunchTarget?
            if !services.initialCLIHandled && benchmarkProject == nil {
                services.initialCLIHandled = true
                cliTarget = CLIInvocationParser.parseArguments(args)
            } else {
                cliTarget = nil
            }
            if let project = benchmarkProject ?? cliTarget?.projectURL {
                await model.open(project)
                if let target = cliTarget {
                    if target.openInDiff { model.setDiff(true) }
                    if let file = target.relativeFile {
                        let nav = target.line.flatMap { $0 >= 1 ? CodeNavigation.sourceLine($0) : nil }
                        model.select(file, initialNavigation: nav)
                    }
                    #if DEBUG
                        if args.contains("--smoke-screenshot") && args.contains("--smoke-staging") {
                            model.setStagingPresented(true)
                        }
                        if args.contains("--smoke-screenshot") { print("SMOKE mode: \(model.showsDiff)") }
                    #endif
                }
            }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    fileprivate let services = Services()

    func applicationShouldRestoreApplicationState(_ app: NSApplication) -> Bool {
        !ProcessInfo.processInfo.arguments.contains("--benchmark-report")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let args = ProcessInfo.processInfo.arguments
        if BenchmarkProbe.enabled {
            LoffoLocalization.setPreference(.english)
        } else {
            #if DEBUG
                if args.contains("--smoke-zh") {
                    LoffoLocalization.setPreference(.simplifiedChinese)
                } else if args.contains("--smoke-screenshot") {
                    LoffoLocalization.setPreference(.english)
                } else {
                    let storedLang = UserDefaults.standard.string(
                        forKey: LoffoLocalization.defaultsKey)
                    LoffoLocalization.setPreference(
                        storedLang.flatMap(AppLanguagePreference.init(rawValue:)) ?? .system)
                }
            #else
                let storedLang = UserDefaults.standard.string(forKey: LoffoLocalization.defaultsKey)
                LoffoLocalization.setPreference(
                    storedLang.flatMap(AppLanguagePreference.init(rawValue:)) ?? .system)
            #endif
        }
        if !BenchmarkProbe.enabled {
            #if DEBUG
                if args.contains("--smoke-dark") {
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                } else if ProcessInfo.processInfo.arguments.contains("--smoke-light") {
                    NSApp.appearance = NSAppearance(named: .aqua)
                } else {
                    let stored = UserDefaults.standard.string(forKey: "Loffo.appearance")
                    let pref = stored.flatMap(AppearancePreference.init(rawValue:)) ?? .system
                    NSApp.appearance = pref.nsAppearance
                }
            #else
                let stored = UserDefaults.standard.string(forKey: "Loffo.appearance")
                let pref = stored.flatMap(AppearancePreference.init(rawValue:)) ?? .system
                NSApp.appearance = pref.nsAppearance
            #endif
        }
        if !BenchmarkProbe.enabled || BenchmarkProbe.activatesForMeasurement {
            NSApp.activate(ignoringOtherApps: true)
        }
        #if DEBUG
            SmokeCapture.scheduleIfRequested()
        #endif
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let target = CLIInvocationParser.parseURL(url) else { continue }
            services.windowTracker.openOrFocus(
                PendingWindowRequest(
                    projectURL: target.projectURL,
                    relativeFile: target.relativeFile,
                    line: target.line,
                    openInDiff: target.openInDiff),
                preferNewWindow: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
