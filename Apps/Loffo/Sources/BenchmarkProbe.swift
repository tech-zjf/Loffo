import AppKit
import CryptoKit
import Darwin
import LoffoFeatures
import SwiftUI

/// Opt-in measurement metadata only. No source text is written to the report.
/// Native text agreement is not a claim that a compositor frame has been presented.
@MainActor enum BenchmarkProbe {
    private struct Placement {
        let displayID: UInt32
        let frames: [Int: NSRect]

        @MainActor func matches(_ windows: [NSWindow]) -> Bool {
            guard windows.count == frames.count else { return false }
            return windows.allSatisfy { window in
                guard let expected = frames[window.windowNumber],
                    BenchmarkProbe.displayID(of: window.screen) == displayID
                else { return false }
                let actual = window.frame
                return abs(expected.minX - actual.minX) <= 1 && abs(expected.minY - actual.minY) <= 1
                    && abs(expected.width - actual.width) <= 1 && abs(expected.height - actual.height) <= 1
            }
        }
    }

    private final class Entry {
        weak var model: WorkspaceModel?
        weak var window: NSWindow?
        let project: URL?
        init(_ model: WorkspaceModel, project: URL?) {
            self.model = model
            self.project = project
        }
    }
    private static let arguments = ProcessInfo.processInfo.arguments
    private static let diffMode: String? = {
        guard let i = arguments.firstIndex(of: "--benchmark-verify-diff"), i + 1 < arguments.count else {
            return nil
        }
        return arguments[i + 1]
    }()
    static var enabled: Bool { destination != nil }
    static var activatesForMeasurement: Bool {
        enabled && arguments.contains("--benchmark-activate")
    }
    private static let destination: URL? = {
        guard let index = arguments.firstIndex(of: "--benchmark-report"), arguments.count > index + 1,
            arguments[index + 1].hasPrefix("/")
        else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
    }()
    private static let projects: [URL] = {
        let indices = arguments.indices.filter { arguments[$0] == "--benchmark-project" }
        guard !indices.isEmpty else { return [] }
        guard indices.count <= 5,
            indices.allSatisfy({
                arguments.count > $0 + 1 && arguments[$0 + 1].hasPrefix("/")
            })
        else {
            print("BENCHMARK CONFIGURATION ERROR: use 1–5 absolute --benchmark-project paths")
            return []
        }
        return indices.map { URL(fileURLWithPath: arguments[$0 + 1]).standardizedFileURL }
    }()
    static var requestedWindowCount: Int? {
        guard enabled else { return nil }
        if !projects.isEmpty { return projects.count }
        guard let index = arguments.firstIndex(of: "--benchmark-windows"), arguments.count > index + 1,
            let count = Int(arguments[index + 1]), (1...5).contains(count)
        else { return nil }
        return count
    }
    private static var entries: [Entry] = []
    private static var scheduled = false
    private static var arrangement = "not requested"
    // A one-window control can occupy the first cell of the real five-window layout.
    private static let usesFiveWindowCell = arguments.contains("--benchmark-five-window-cell")
    private static var placementImpossible = false
    private static var placement: Placement?

    private static var windowCycles: BenchmarkWindowCycles?
    static var requestsWindowCycles: Bool {
        enabled && arguments.contains("--benchmark-retain-windows") && [2, 5].contains(projects.count)
    }

    static func installWindowCycles(
        open: @escaping () -> Void, resources: @escaping () async -> [String: Int]
    ) {
        guard requestsWindowCycles, windowCycles == nil, let destination else { return }
        windowCycles = BenchmarkWindowCycles(
            directory: destination.deletingLastPathComponent(), open: open, resources: resources)
    }

    static func removeCyclingWindow() -> (model: WorkspaceModel, window: NSWindow)? {
        guard requestsWindowCycles, entries.count == projects.count, let last = entries.last,
            let model = last.model, let window = last.window, let current = placement,
            current.matches(entries.compactMap(\.window))
        else { return nil }
        entries.removeLast()
        placement = Placement(
            displayID: current.displayID, frames: current.frames.filter { $0.key != window.windowNumber })
        return (model, window)
    }

    static func cyclePlacementReady(closing: Bool) -> Bool {
        let windows = entries.compactMap(\.window)
        guard windows.count == projects.count - (closing ? 1 : 0) else { return false }
        if placement?.matches(windows) == true { return true }
        return !closing && arrangeWindows()
    }

    private static let verifiesReviewMark = arguments.contains("--benchmark-mark-reviewed")
    private static var reviewShortcutHandled = false
    private static var requestedReviewRevalidation = false

    /// Exercise the real toolbar shortcut once, in the single window opened for archive verification.
    private static func initialReviewMarkReady() -> Bool {
        guard verifiesReviewMark else { return true }
        guard entries.count == 1, let model = entries[0].model, let window = entries[0].window,
            model.selected == "reading.ts", model.canReview
        else { return false }
        if !reviewShortcutHandled {
            guard !model.reviewed,
                let key = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command, .option],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: "r", charactersIgnoringModifiers: "r", isARepeat: false,
                    keyCode: 15)
            else { return false }
            reviewShortcutHandled = window.performKeyEquivalent(with: key)
        }
        guard reviewShortcutHandled, model.reviewed else { return false }
        if !requestedReviewRevalidation {
            // Drive the selected-file validation path with the same bytes. It must still read the
            // real repository and confirm the same version before producing the initial receipt.
            requestedReviewRevalidation = true
            model.refresh(immediate: true, selectedFileChanged: true)
            return false
        }
        return true
    }

    private static var standardModelsReady: Bool {
        entries.allSatisfy({ entry in
            guard let model = entry.model, let p = model.presentation else {
                return false
            }
            if let diffMode {
                let actual = model.sideBySideEnabled ? "side-by-side" : "unified"
                return model.showsDiff && actual == diffMode && !p.syntax.isEmpty
                    && (actual == "unified" || p.sideBySide != nil)
            }
            return !model.showsDiff && p.syntax.count == 80_000
        })
    }

    static func recordCycle(to url: URL, closing: Bool, resources: [String: Int]) -> Bool {
        guard standardModelsReady else { return false }
        return record(
            to: url, verifyStandard: true, expectedCount: projects.count - (closing ? 1 : 0),
            cycleResources: resources, note: "Retained-window native endpoint.")
    }

    static func reportCycleFailure(to url: URL, reason: String) {
        record(to: url, note: reason)
    }

    private static var endRequest: DispatchSourceSignal?

    /// The dedicated launcher asks for one final native snapshot after the idle counters stop.
    private static func observeEndRequest(_ capture: @escaping @MainActor @Sendable () -> Void) {
        signal(SIGUSR1, SIG_IGN)
        let request = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        request.setEventHandler { MainActor.assumeIsolated { capture() } }
        endRequest = request
        request.resume()
    }

    @discardableResult static func register(_ model: WorkspaceModel) -> URL? {
        guard let destination else { return nil }
        if let entry = entries.first(where: { $0.model === model }) { return entry.project }
        let project = entries.count < projects.count ? projects[entries.count] : nil
        entries.append(Entry(model, project: project))
        if !scheduled {
            scheduled = true
            if diffMode != nil || arguments.contains("--benchmark-verify-reading") {
                let endURL = destination.deletingLastPathComponent().appendingPathComponent(
                    destination.deletingPathExtension().lastPathComponent + "-end.json")
                observeEndRequest {
                    if let cycles = windowCycles, cycles.finished {
                        Task {
                            let values = await cycles.checkpoint()
                            guard recordCycle(to: endURL, closing: true, resources: values) else {
                                reportCycleFailure(to: endURL, reason: "Retained final snapshot failed.")
                                return
                            }
                            if arguments.contains("--benchmark-close-after-end-report") {
                                for window in entries.compactMap(\.window) { window.performClose(nil) }
                            }
                        }
                        return
                    }
                    let count = requestedWindowCount
                    guard
                        record(
                            to: endURL, verifyStandard: true, expectedCount: count,
                            note: "Native state after sampling.")
                    else {
                        record(to: endURL, note: "Final native state did not match the requested workload.")
                        return
                    }
                    if arguments.contains("--benchmark-close-after-end-report") {
                        let windows = entries.compactMap(\.window)
                        for window in windows { window.performClose(nil) }
                    }
                }
            }
            Task {
                if arguments.contains("--benchmark-arrange") {
                    for _ in 0..<20 {
                        if entries.compactMap(\.window).count >= (requestedWindowCount ?? 1) { break }
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                    if !arrangeWindows(), entries.compactMap(\.window).count == requestedWindowCount,
                        placementImpossible
                    {
                        record(to: destination, note: arrangement)
                        return
                    }
                }
                if arguments.contains("--benchmark-verify-reading") || diffMode != nil {
                    // This opt-in preflight ends before the external readiness/idle clock starts.
                    let deadline = ContinuousClock.now + .seconds(75)
                    while ContinuousClock.now < deadline {
                        let count = requestedWindowCount ?? 1
                        if entries.count == count,
                            standardModelsReady,
                            placement?.matches(entries.compactMap(\.window)) == true,
                            initialReviewMarkReady(),
                            record(
                                to: destination, verifyStandard: true,
                                note: "Verified native document state before the external settling interval.")
                        {
                            return
                        }
                        if placement?.matches(entries.compactMap(\.window)) != true { _ = arrangeWindows() }
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                    }
                    record(to: destination, note: "Native document preflight expired.")
                    return
                }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                // SwiftUI or a display change can replace an early window frame. When a
                // specific display was requested, reapply once and settle on that display.
                if arguments.contains("--benchmark-arrange"), arguments.contains("--benchmark-display"),
                    placement?.matches(entries.compactMap(\.window)) != true, arrangeWindows()
                {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
                record(to: destination)
            }
        }
        return project
    }

    static func attach(_ model: WorkspaceModel, to window: NSWindow?) {
        if window != nil { register(model) }
        entries.first(where: { $0.model === model })?.window = window
    }

    private static func displayID(of screen: NSScreen?) -> UInt32? {
        screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
    }

    private static func arrangeWindows() -> Bool {
        placement = nil
        placementImpossible = false
        if !projects.isEmpty {
            let unrelated = entries.filter { $0.project == nil }
            for entry in unrelated { entry.window?.close() }
            entries.removeAll { $0.project == nil }
        }
        let windows = entries.compactMap(\.window)
        let screen: NSScreen?
        if let index = arguments.firstIndex(of: "--benchmark-display") {
            guard arguments.count > index + 1, let desired = UInt32(arguments[index + 1]), desired != 0,
                let chosen = NSScreen.screens.first(where: { displayID(of: $0) == desired })
            else {
                arrangement = "requested benchmark display is invalid or unavailable"
                return false
            }
            screen = chosen
        } else {
            screen = NSScreen.screens.max(by: { $0.visibleFrame.width < $1.visibleFrame.width })
        }
        guard let screen, let displayID = displayID(of: screen), !windows.isEmpty else {
            arrangement = "no windows or screens available"
            return false
        }
        let area = screen.visibleFrame
        if usesFiveWindowCell, requestedWindowCount != 1 || windows.count != 1 {
            arrangement = "five-window cell baseline requires a single project window"
            placementImpossible = true
            return false
        }
        let usesDocumentCohort = arguments.contains("--benchmark-document-cohort")
        if usesDocumentCohort, windows.count != 5 {
            arrangement = "document cohort requires exactly five project windows"
            placementImpossible = true
            return false
        }
        let cohort = usesFiveWindowCell || usesDocumentCohort
        let frames: [NSRect]?
        if cohort {
            frames = Self.cohortFrames(for: windows.count, in: area)
        } else {
            frames = Self.tileFrames(for: windows.count, in: area)
        }
        guard let frames else {
            placementImpossible = true
            arrangement =
                "selected screen cannot fit all windows at the requested document mode’s minimum size"
            return false
        }
        // The runner can request foreground once after it verifies the ready document.
        var expectedFrames: [Int: NSRect] = [:]
        for (window, frame) in zip(windows, frames) {
            window.setFrame(frame, display: true)
            expectedFrames[window.windowNumber] = frame
        }
        if cohort, let foreground = windows.last {
            foreground.makeKeyAndOrderFront(nil)
        }
        placement = Placement(displayID: displayID, frames: expectedFrames)
        arrangement =
            cohort
            ? "foreground document cohort placement requested"
            : "display placement requested"
        return true
    }

    private static func cohortFrames(for count: Int, in area: NSRect) -> [NSRect]? {
        guard count > 0 else { return nil }
        var minimum = WorkspaceView.minimumWindowSize
        if diffMode == "side-by-side" { minimum.width = WorkspaceView.minimumDefaultSplitWindowWidth }
        let size = NSSize(width: min(1280, area.width), height: min(720, area.height))
        guard size.width >= minimum.width, size.height >= minimum.height else { return nil }
        let frame = NSRect(
            x: area.midX - size.width / 2, y: area.midY - size.height / 2,
            width: size.width, height: size.height)
        return Array(repeating: frame, count: count)
    }

    private static func tileFrames(for count: Int, in area: NSRect) -> [NSRect]? {
        guard count > 0 else { return nil }
        var minimum = WorkspaceView.minimumWindowSize
        if diffMode == "side-by-side" { minimum.width = WorkspaceView.minimumDefaultSplitWindowWidth }
        let maximum = NSSize(width: 1280, height: 720)
        let columns = (1...count).compactMap { columnCount -> (Int, Int, CGFloat)? in
            let rowCount = (count + columnCount - 1) / columnCount
            let cellWidth = area.width / CGFloat(columnCount)
            let cellHeight = area.height / CGFloat(rowCount)
            guard cellWidth >= minimum.width, cellHeight >= minimum.height else { return nil }
            return (columnCount, rowCount, min(cellWidth, maximum.width) * min(cellHeight, maximum.height))
        }
        guard let (columnCount, rowCount, _) = columns.max(by: { $0.2 < $1.2 }) else { return nil }

        let cellWidth = area.width / CGFloat(columnCount)
        let cellHeight = area.height / CGFloat(rowCount)
        let windowWidth = min(cellWidth, maximum.width)
        let windowHeight = min(cellHeight, maximum.height)
        return (0..<count).map { index in
            let column = index % columnCount
            let row = index / columnCount
            let cellMinX = area.minX + CGFloat(column) * cellWidth
            let cellMaxY = area.maxY - CGFloat(row) * cellHeight
            return NSRect(
                x: cellMinX + (cellWidth - windowWidth) / 2,
                y: cellMaxY - cellHeight + (cellHeight - windowHeight) / 2,
                width: windowWidth, height: windowHeight)
        }
    }

    #if DEBUG
        static func captureNow(to destination: URL) {
            guard enabled else { return }
            record(
                to: destination,
                note: "On-demand observation; native readiness is not frame-presented evidence.")
        }

        static func nativeTextMatches(_ model: WorkspaceModel) -> Bool? {
            guard enabled, let view = entries.first(where: { $0.model === model })?.window?.contentView else {
                return nil
            }
            guard let text = model.presentation?.text else { return false }
            return descendants(view).compactMap { $0 as? NSTextView }.contains {
                $0.string.utf8.elementsEqual(text.utf8)
            }
        }
    #endif

    @discardableResult private static func record(
        to destination: URL, verifyStandard: Bool = false, expectedCount: Int? = nil,
        cycleResources: [String: Int]? = nil,
        note: String =
            "One observation after a 30-second settling period; native readiness is not frame-presented evidence. Overlap sums are diagnostic, not OS-wide visible-area measurements."
    ) -> Bool {
        let live = entries.filter { $0.model != nil }
        let windows = live.compactMap(\.window).filter { $0.isVisible && $0.contentView != nil }
        if verifyStandard {
            let count = expectedCount ?? requestedWindowCount ?? 1
            guard live.count == count, windows.count == count,
                placement?.matches(windows) == true
            else { return false }
        }
        let reports: [[String: Any]] = live.compactMap { entry in
            guard let model = entry.model else { return nil }
            let textViews = entry.window?.contentView.map(descendants)?.compactMap { $0 as? NSTextView } ?? []
            let matches =
                model.presentation.map { presentation in
                    textViews.filter { $0.string.utf8.elementsEqual(presentation.text.utf8) }
                } ?? []
            let editor = matches.first
            let viewportHeight = editor?.enclosingScrollView?.contentView.bounds.height ?? 0
            let changesCount: Int?
            switch model.changesIndicator {
            case .count(let count): changesCount = count
            case .clean: changesCount = 0
            default: changesCount = nil
            }
            let git: [String: Any] = [
                "branch": model.branchLabel,
                "usesGitListing": model.repositorySupportsChanges,
                "monitoring": model.monitoringAvailable,
                "changesCount": changesCount.map { $0 as Any } ?? NSNull(),
                "refreshing": model.isRefreshingFiles,
                "listingWarning": model.fileListingWarning ?? "",
                "changesError": model.changesError ?? "",
            ]
            let comparisonLayout = model.sideBySideEnabled ? "side-by-side" : "unified"
            var reading: [String: Any] = [
                "project": model.root?.path ?? "", "listedFiles": model.files.count,
                "git": git,
                "selected": model.selected ?? "", "mode": model.showsDiff ? comparisonLayout : "reading",
                "updating": model.isUpdating, "error": model.error ?? "",
                "bytes": model.presentation?.text.utf8.count ?? 0,
                "syntaxSpans": model.presentation?.syntax.count ?? 0,
                "coarse": model.presentation?.diff?.isCoarse ?? false,
                "windowNumber": entry.window?.windowNumber ?? -1,
                "nativeTextMatches": matches.count,
                "textKit2": !matches.isEmpty && matches.allSatisfy { $0.textLayoutManager != nil },
                "textViewHeight": editor?.frame.height ?? 0,
                "viewportHeight": viewportHeight,
                "documentViewportHeightRatio": viewportHeight > 0
                    ? (editor?.frame.height ?? 0) / viewportHeight : 0,
                "verticallyResizable": editor?.isVerticallyResizable ?? false,
            ]
            if verifiesReviewMark, let selected = model.selected {
                reading["reviewMark"] = [
                    "shortcutHandled": reviewShortcutHandled,
                    "revalidationRequested": requestedReviewRevalidation,
                    "canReview": model.canReview,
                    "reviewed": model.reviewed, "sidebarReviewed": model.isReviewed(selected),
                ]
            }
            if verifyStandard, let diffMode, let p = model.presentation,
                let evidence = BenchmarkDiffEvidence.capture(
                    p, views: textViews, split: diffMode == "side-by-side")
            {
                reading["comparison"] = evidence
                reading["editorViewports"] = evidence["editorViewports"]
            }
            if verifyStandard, diffMode == nil, let editor, let storage = editor.textStorage,
                storage.length > 0
            {
                // Inspect a laid-out line and its actual text colors without archiving source text.
                if let size = editor.enclosingScrollView?.contentView.bounds.size {
                    reading["editorViewports"] = [[size.width, size.height]]
                }
                let bounds: NSRect
                if let clipView = editor.enclosingScrollView?.contentView {
                    bounds = editor.convert(clipView.bounds, from: clipView)
                } else {
                    bounds = editor.visibleRect
                }
                let point = NSPoint(
                    x: max(editor.textContainerOrigin.x + 2, bounds.minX + 2),
                    y: bounds.minY + 10)
                if bounds.contains(point) {
                    let index = editor.characterIndexForInsertion(at: point)
                    let source = storage.string as NSString
                    if index < source.length {
                        let range = source.lineRange(for: NSRange(location: index, length: 0))
                        let line = source.substring(with: range).trimmingCharacters(in: .newlines)
                        var colors = Set<NSColor>()
                        storage.enumerateAttribute(.foregroundColor, in: range) { value, _, _ in
                            if let color = value as? NSColor { colors.insert(color) }
                        }
                        reading["visibleLineIndex"] = storage.string.utf16.prefix(range.location).reduce(0) {
                            $0 + ($1 == 10 ? 1 : 0)
                        }
                        reading["visibleLineSHA256"] = SHA256.hash(data: Data(line.utf8)).map {
                            String(format: "%02x", $0)
                        }.joined()
                        reading["highlightedSyntax"] = colors.count >= 2
                    }
                }
            }
            return reading
        }
        if verifyStandard
            && !reports.allSatisfy({ row in
                let git = row["git"] as? [String: Any]
                let contentReady =
                    diffMode == nil
                    ? row["highlightedSyntax"] as? Bool == true && row["nativeTextMatches"] as? Int == 1
                    : row["comparison"] != nil && row["mode"] as? String == diffMode
                return contentReady
                    && row["updating"] as? Bool == false && git?["changesCount"] as? Int == 100
                    && git?["monitoring"] as? Bool == true && git?["refreshing"] as? Bool == false
            })
        {
            return false
        }
        let windowReports: [[String: Any]] = windows.map { window in
            let overlap = windows.filter { $0 !== window }.reduce(CGFloat.zero) {
                let intersection = window.frame.intersection($1.frame)
                return $0 + (intersection.isNull ? 0 : intersection.width * intersection.height)
            }
            return [
                "number": window.windowNumber, "frame": rectangle(window.frame),
                "displayID": displayID(of: window.screen) ?? 0,
                "contentBounds": rectangle(window.contentView?.bounds ?? .zero),
                "unoccluded": window.occlusionState.contains(.visible),
                "overlapWithOtherBenchmarkWindows": overlap,
                "screenScale": window.backingScaleFactor,
            ]
        }
        var payload: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier, "timestamp": Date().ISO8601Format(),
            "appActive": NSApp.isActive, "windowCount": windows.count,
            "unoccludedWindows": windows.filter { $0.occlusionState.contains(.visible) }.count,
            "distinctProjects": Set(reports.compactMap { $0["project"] as? String }).count,
            "windows": windowReports, "models": reports, "arrangement": arrangement,
            "screens": NSScreen.screens.map {
                [
                    "frame": rectangle($0.frame),
                    "displayID": displayID(of: $0) ?? 0,
                    "visibleFrame": rectangle($0.visibleFrame), "scale": $0.backingScaleFactor,
                    "maximumFramesPerSecond": $0.maximumFramesPerSecond,
                ] as [String: Any]
            },
            "note": note, "nativePreflightVerified": verifyStandard, "verifiesViewports": verifyStandard,
        ]
        if let cycleResources { payload["cycleResources"] = cycleResources }
        if let placement {
            payload["arrangementDisplayID"] = placement.displayID
            payload["arrangementConfirmed"] = placement.matches(windows)
            payload["layoutSlotCount"] = usesFiveWindowCell ? 5 : windows.count
        }
        do {
            let data = try JSONSerialization.data(
                withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: destination, options: .atomic)
            print("BENCHMARK: \(destination.path)")
        } catch {
            print("BENCHMARK FAILED: \(error.localizedDescription)")
            return false
        }
        return true
    }

    private static func rectangle(_ rect: NSRect) -> [CGFloat] {
        [rect.minX, rect.minY, rect.width, rect.height]
    }
    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}

struct BenchmarkWindowBinding: NSViewRepresentable {
    let model: WorkspaceModel
    func makeNSView(context: Context) -> BenchmarkWindowView { BenchmarkWindowView(model: model) }
    func updateNSView(_ view: BenchmarkWindowView, context: Context) {}
}

@MainActor final class BenchmarkWindowView: NSView {
    private weak var model: WorkspaceModel?
    init(model: WorkspaceModel) {
        self.model = model
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let model { BenchmarkProbe.attach(model, to: window) }
    }
}
