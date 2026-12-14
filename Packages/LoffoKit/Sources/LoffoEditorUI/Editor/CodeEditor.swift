import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoProcessing
import OSLog
import SwiftUI

private enum EditorFocusAction: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable () -> Void)? = nil
}

extension EnvironmentValues {
    public var loffoEditorFocused: (@MainActor @Sendable () -> Void)? {
        get { self[EditorFocusAction.self] }
        set { self[EditorFocusAction.self] = newValue }
    }
}

public struct CodeEditor: NSViewRepresentable {
    public let presentation: CodePresentation?
    public let navigation: CodeNavigation?
    public let accessibilityName: String
    private let readingSession: EditorReadingSession?
    public let syntaxTheme: EditorSyntaxTheme
    public let diffSide: CodeDiffSide?
    public let viewportLink: LinkedEditorViewport?
    public let processingAdmission: WorkAdmission
    private let onDisplayChange: (@MainActor (UUID, UUID?) -> Void)?
    public let editorContentIndexCache: EditorContentIndexCache?
    public init(
        presentation: CodePresentation?, navigation: CodeNavigation? = nil,
        accessibilityName: String = "Code",
        syntaxTheme: EditorSyntaxTheme = .standard, diffSide: CodeDiffSide? = nil,
        viewportLink: LinkedEditorViewport? = nil, processingAdmission: WorkAdmission = WorkAdmission(),
        editorContentIndexCache: EditorContentIndexCache? = nil, readingSession: EditorReadingSession? = nil,
        onDisplayChange: (@MainActor (UUID, UUID?) -> Void)? = nil
    ) {
        self.onDisplayChange = onDisplayChange
        self.readingSession = readingSession
        self.presentation = presentation
        self.navigation = navigation
        self.accessibilityName = accessibilityName
        self.syntaxTheme = syntaxTheme
        self.diffSide = diffSide
        self.viewportLink = viewportLink
        self.processingAdmission = processingAdmission
        self.editorContentIndexCache = editorContentIndexCache
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(
            processingAdmission: processingAdmission,
            contentIndexCache: editorContentIndexCache
                ?? EditorContentIndexCache(admission: processingAdmission))
    }
    public func makeNSView(context: Context) -> NSView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true
        let text = TrackingTextView(usingTextLayoutManager: true)
        text.setAccessibilityLabel(accessibilityName)
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.drawsBackground = false
        text.font = EditorTypography.code
        text.textContainerInset = NSSize(width: 20, height: 4)
        text.isHorizontallyResizable = true
        // Line height is fixed; size the scroll document explicitly instead of asking TextKit
        // to lay out every paragraph to discover its height.
        text.isVerticallyResizable = false
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.containerSize = text.maxSize
        text.textContainer?.widthTracksTextView = false
        scroll.documentView = text
        let surface = EditorSurface(scroll: scroll, gutterWidth: Self.gutterWidth(diffSide))
        surface.diffSide = diffSide
        context.coordinator.onDisplayChange = onDisplayChange
        context.coordinator.readingSession = readingSession
        readingSession?.attach(context.coordinator)
        context.coordinator.connect(text, surface: surface, diffSide: diffSide, viewportLink: viewportLink)
        return surface
    }
    public static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.disconnect()
    }
    public func updateNSView(_ view: NSView, context: Context) {
        (view as? EditorSurface)?.scrollBehavior.trackInsets = context.environment.loffoScrollTrackInsets
        context.coordinator.textView?.onFocus = context.environment.loffoEditorFocused
        context.coordinator.name(accessibilityName)
        context.coordinator.link(diffSide: diffSide, viewportLink: viewportLink)
        context.coordinator.bind(readingSession, hasContent: presentation != nil)
        context.coordinator.onDisplayChange = onDisplayChange
        if let presentation { context.coordinator.submit(presentation, theme: syntaxTheme) }
        context.coordinator.navigate(navigation)
    }

    private static func gutterWidth(_ side: CodeDiffSide?) -> CGFloat {
        side == nil ? 118 : 70
    }

    @MainActor public final class Coordinator {
        private let processingAdmission: WorkAdmission
        private let contentIndexCache: EditorContentIndexCache
        fileprivate weak var textView: TrackingTextView?
        private weak var scrollView: NSScrollView?
        private weak var ruler: LineGutter?
        private weak var surface: EditorSurface?
        private var current: CodePresentation?
        private var diffSide: CodeDiffSide?
        private var viewportLink: LinkedEditorViewport?
        private var pending: CodePresentation?
        private var syntaxIndex = SyntaxSpanIndex([])
        private var lineStarts: [Int] = [0]
        private var relocatedLine: Int?
        private var relocating = false
        private var latestRequestedID: UUID?
        private var syntaxTheme = EditorSyntaxTheme.standard
        fileprivate var readingSession: EditorReadingSession?
        private let displayOwner = UUID()
        fileprivate var onDisplayChange: (@MainActor (UUID, UUID?) -> Void)?
        private var applying = false
        private var preparationTask: Task<Void, Never>?
        private var preparationID = UUID()
        private var decorating = false
        private var replacingText = false
        private var decoratedRange: NSRange?
        private var pendingNavigation: CodeNavigation?
        private var lastNavigation: UUID?
        private let signposter = OSSignposter(subsystem: "app.loffo", category: "Editor")
        private var observer: NSObjectProtocol?
        private var resizeObserver: NSObjectProtocol?

        init(
            processingAdmission: WorkAdmission = WorkAdmission(),
            contentIndexCache: EditorContentIndexCache? = nil
        ) {
            self.processingAdmission = processingAdmission
            self.contentIndexCache =
                contentIndexCache ?? EditorContentIndexCache(admission: processingAdmission)
        }

        func connect(
            _ text: TrackingTextView, surface: EditorSurface, diffSide: CodeDiffSide? = nil,
            viewportLink: LinkedEditorViewport? = nil
        ) {
            let scroll = surface.scroll
            let ruler = surface.gutter
            self.surface = surface
            self.diffSide = diffSide
            self.viewportLink = viewportLink
            if let diffSide, let viewportLink {
                viewportLink.attach(scroll, side: diffSide, restoresPosition: readingSession != nil)
            }
            textView = text
            scrollView = scroll
            self.ruler = ruler
            text.selectionEnded = { [weak self] in
                self?.drain()
                self?.applyNavigationIfReady()
            }
            scroll.contentView.postsBoundsChangedNotifications = true
            scroll.contentView.postsFrameChangedNotifications = true
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let side = self.diffSide {
                        self.viewportLink?.synchronize(from: scroll, side: side)
                    }
                    self.relocateViewport()
                    self.decorate()
                    self.ruler?.needsDisplay = true
                    self.surface?.needsDisplay = true
                }
            }
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scroll.contentView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.decorate() }
            }
        }
        fileprivate func link(diffSide: CodeDiffSide?, viewportLink: LinkedEditorViewport?) {
            guard self.diffSide != diffSide || self.viewportLink !== viewportLink else { return }
            self.diffSide = diffSide
            self.viewportLink = viewportLink
            surface?.diffSide = diffSide
            if let diffSide, let viewportLink, let scrollView {
                viewportLink.attach(scrollView, side: diffSide)
            }
        }
        fileprivate func name(_ name: String) { textView?.setAccessibilityLabel(name) }

        fileprivate func navigate(_ request: CodeNavigation?) {
            pendingNavigation = request
            applyNavigationIfReady()
        }

        private func applyNavigationIfReady() {
            guard let request = pendingNavigation, let current, current.id == latestRequestedID,
                let textView, !textView.isTrackingSelection, let scrollView
            else { return }
            pendingNavigation = nil
            guard request.id != lastNavigation else { return }
            lastNavigation = request.id
            var origin = scrollView.contentView.bounds.origin
            origin.y = CGFloat(min(request.line, lineStarts.count - 1)) * LoffoMetrics.line
            EditorSurface.scrollDocument(in: scrollView, to: origin)
            textView.needsDisplay = true
            ruler?.needsDisplay = true
        }
        func submit(_ value: CodePresentation, theme: EditorSyntaxTheme) {
            if syntaxTheme != theme {
                syntaxTheme = theme
                decoratedRange = nil
                if current?.id == value.id { decorate() }
            }
            // A SwiftUI update can resubmit the same presentation while its first paint is preparing.
            if latestRequestedID == value.id, let preparationTask, !preparationTask.isCancelled { return }
            latestRequestedID = value.id
            if current?.id == value.id {
                pending = nil
                preparationTask?.cancel()
                return
            }
            guard pending?.id != value.id else { return }
            pending = value
            preparationTask?.cancel()
            drain()
        }
        private func drain() {
            guard !applying, textView?.isTrackingSelection != true, let next = pending else { return }
            pending = nil
            applying = true
            let requestID = UUID()
            preparationID = requestID
            let sameReadingContent =
                next.readingContentID != nil && next.readingContentID == current?.readingContentID
            let isInitialPresentation = current == nil
            let savedPosition = isInitialPresentation ? readingSession?.position : nil
            let old = current?.text ?? ""
            let previousStarts = lineStarts
            let scrollY = Double(scrollView?.contentView.bounds.minY ?? 0)
            let cost = max(64 * 1_024, next.estimatedCacheBytes)
            preparationTask = Task { [weak self, processingAdmission, contentIndexCache, diffSide] in
                do {
                    let index = try await contentIndexCache.index(
                        for: next, side: diffSide, estimatedBytes: cost,
                        currentReadingLineStarts: sameReadingContent ? previousStarts : nil)
                    let update: (TextPatch?, EditorReadingSession.Restoration?)
                    if sameReadingContent, savedPosition == nil {
                        update = (nil, nil)
                    } else if isInitialPresentation, let length = next.readingUTF16Length {
                        // Decode already validated the coordinates for this insertion into empty storage.
                        let restoration: EditorReadingSession.Restoration?
                        if let savedPosition {
                            restoration = try await processingAdmission.run(
                                memory: .bytes(cost), urgency: .interactive
                            ) {
                                try savedPosition.mapped(to: next, lineStarts: index.lineStarts)
                            }
                        } else {
                            restoration = nil
                        }
                        update = (
                            TextPatch(
                                range: NSRange(), replacement: next.text, replacementUTF16Length: length),
                            restoration
                        )
                    } else {
                        update = try await processingAdmission.run(
                            memory: .bytes(cost), urgency: .interactive
                        ) {
                            let patch = sameReadingContent ? nil : try TextPatch.between(old, next.text)
                            let position = try savedPosition?.mapped(to: next, lineStarts: index.lineStarts)
                            return (patch, position)
                        }
                    }
                    let (patch, restoredPosition) = update
                    guard let self, self.preparationID == requestID else { return }
                    guard !Task.isCancelled, self.latestRequestedID == next.id, self.textView != nil else {
                        self.finishPreparation(requestID)
                        return
                    }
                    if self.textView?.isTrackingSelection == true {
                        if self.pending == nil { self.pending = next }
                        self.finishPreparation(requestID)
                        return
                    }
                    if let patch {
                        let anchor = ScrollAnchor.capture(lineStarts: previousStarts, y: scrollY)
                        self.apply(
                            next, patch: patch,
                            restoredY: anchor.restoredY(lineStarts: index.lineStarts, patch: patch),
                            capturedY: scrollY, starts: index.lineStarts, index: index.syntax,
                            restoration: restoredPosition)
                    } else {
                        self.current = next
                        self.syntaxIndex = index.syntax
                        self.decoratedRange = nil
                        self.decorate()
                    }
                    if let onDisplayChange = self.onDisplayChange, let text = self.textView {
                        let id = next.id
                        text.afterVisibleDraw = { [weak self] in
                            guard let self, self.current?.id == id else { return }
                            onDisplayChange(self.displayOwner, id)
                        }
                        text.needsDisplay = true
                    }
                    if let savedPosition {
                        self.readingSession?.record(nil, from: self)
                        self.lastNavigation = savedPosition.navigationID
                    }
                    if isInitialPresentation, let diffSide {
                        self.viewportLink?.didPresent(
                            side: diffSide, hasSourceLine: savedPosition?.hasSourceLine ?? false,
                            hadFocus: savedPosition?.hadFocus ?? false)
                    }
                    self.applyNavigationIfReady()
                    self.finishPreparation(requestID)
                } catch is CancellationError {
                    guard let self, self.preparationID == requestID else { return }
                    self.finishPreparation(requestID)
                } catch {
                    guard let self, self.preparationID == requestID else { return }
                    Logger(subsystem: "app.loffo", category: "Editor")
                        .error("Editor preparation failed: \(error.localizedDescription, privacy: .public)")
                    self.finishPreparation(requestID)
                }
            }
        }
        private func finishPreparation(_ requestID: UUID) {
            guard preparationID == requestID else { return }
            preparationTask = nil
            applying = false
            drain()
        }
        private func apply(
            _ next: CodePresentation, patch: TextPatch, restoredY: Double, capturedY: Double, starts: [Int],
            index: SyntaxSpanIndex, restoration: EditorReadingSession.Restoration?
        ) {
            let interval = signposter.beginInterval("presentationApplied")
            defer { signposter.endInterval("presentationApplied", interval) }
            guard let text = textView, let storage = text.textStorage else { return }
            let selection = text.selectedRange()
            var scroll = scrollView?.contentView.bounds.origin ?? .zero
            // If the user scrolled while a patch was computed, do not undo that input.
            if abs(Double(scroll.y) - capturedY) < 0.5 {
                scroll.y = restoration?.origin.y ?? CGFloat(restoredY)
            }
            // Establish the document extent before changing the text storage. Otherwise TextKit
            // may lay out every paragraph while the document still has its old viewport-sized frame.
            replacingText = true
            ruler?.lineCount = starts.count
            surface?.updateDocumentHeight()
            storage.beginEditing()
            let changesText = patch.range.length > 0 || !patch.replacement.isEmpty
            if changesText { storage.replaceCharacters(in: patch.range, with: patch.replacement) }
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = LoffoMetrics.line
            paragraph.maximumLineHeight = LoffoMetrics.line
            if changesText {
                storage.setAttributes(
                    [
                        .font: EditorTypography.code,
                        .foregroundColor: NSColor(syntaxTheme.foreground),
                        .paragraphStyle: paragraph,
                    ], range: NSRange(location: patch.range.location, length: patch.replacementUTF16Length))
            }
            text.diffDisplay = next.rows.map { (rows: $0, lineStarts: starts) }
            let modeChanged = (current?.diff == nil) != (next.diff == nil)
            surface?.gutterWidth = diffSide == nil ? (next.diff == nil ? 48 : 118) : 70
            surface?.diffSide = diffSide
            if let restoration { scroll.x = restoration.origin.x } else if modeChanged { scroll.x = 0 }
            storage.endEditing()
            current = next
            syntaxIndex = index
            lineStarts = starts
            replacingText = false
            decoratedRange = nil
            relocatedLine = nil
            text.needsDisplay = true
            ruler?.diffLines = next.diff?.lines
            ruler?.displayRows = next.rows
            let newStart = restoration?.selection.location ?? patch.map(selection.location)
            let newEnd = restoration.map { NSMaxRange($0.selection) } ?? patch.map(NSMaxRange(selection))
            text.setSelectedRange(
                NSRange(
                    location: min(newStart, storage.length),
                    length: max(0, min(newEnd, storage.length) - min(newStart, storage.length))))
            if restoration?.hadFocus == true, let window = text.window,
                !(window.firstResponder is NSTextView)
            {
                window.makeFirstResponder(text)
            }
            if restoration != nil {
                // Resolve the new gutter and clip dimensions before TextKit estimates the restored fragment.
                surface?.needsLayout = true
                surface?.layoutSubtreeIfNeeded()
                text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
            if let scrollView { EditorSurface.scrollDocument(in: scrollView, to: scroll) }
            ruler?.needsDisplay = true
            surface?.needsDisplay = true
            relocateViewport()
            text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            decorate()
        }
        private func relocateViewport() {
            guard !relocating, let text = textView, let scroll = scrollView,
                let manager = text.textLayoutManager, let content = manager.textContentManager
            else { return }
            let line = min(
                lineStarts.count - 1,
                max(
                    0,
                    Int((scroll.contentView.bounds.minY - text.textContainerInset.height) / LoffoMetrics.line)
                ))
            guard relocatedLine != line else { return }
            guard let location = content.location(content.documentRange.location, offsetBy: lineStarts[line])
            else { return }
            relocatedLine = line
            relocating = true
            defer { relocating = false }
            _ = manager.textViewportLayoutController.relocateViewport(to: location)
        }
        private func decorate() {
            guard !decorating, !replacingText else { return }
            decorating = true
            defer { decorating = false }
            guard let text = textView, current != nil, let scroll = scrollView,
                let storage = text.textStorage
            else { return }
            // The clip can resize before TextKit updates viewportRange. Fixed-height line starts
            // describe the new visible area immediately, including partially visible edge lines.
            let bounds = scroll.contentView.bounds
            let top = max(0, bounds.minY - text.textContainerInset.height)
            let bottom = max(0, bounds.maxY - text.textContainerInset.height)
            let first = min(lineStarts.count - 1, Int(top / LoffoMetrics.line))
            let next = min(lineStarts.count, Int(bottom / LoffoMetrics.line) + 2)
            let start = lineStarts[first]
            let end = next < lineStarts.count ? lineStarts[next] : storage.length
            let lower = min(max(0, start), storage.length)
            let upper = min(max(lower, end), storage.length)
            let visible = NSRange(location: lower, length: upper - lower)
            guard decoratedRange != visible else { return }
            var dirty = [visible]
            if let previous = decoratedRange {
                let shared = NSIntersectionRange(previous, visible)
                if shared.length > 0 {
                    dirty = []
                    if visible.location < shared.location {
                        dirty.append(
                            NSRange(location: visible.location, length: shared.location - visible.location))
                    }
                    if NSMaxRange(shared) < NSMaxRange(visible) {
                        dirty.append(
                            NSRange(
                                location: NSMaxRange(shared),
                                length: NSMaxRange(visible) - NSMaxRange(shared)))
                    }
                }
            }
            storage.beginEditing()
            for range in dirty where range.length > 0 {
                storage.addAttribute(.font, value: EditorTypography.code, range: range)
                storage.addAttribute(.foregroundColor, value: NSColor(syntaxTheme.foreground), range: range)
                for span in syntaxIndex.intersecting(range, storageLength: storage.length) {
                    let intersection = NSIntersectionRange(span.range, range)
                    let color = NSColor(syntaxTheme.color(for: span.kind))
                    storage.addAttribute(.foregroundColor, value: color, range: intersection)
                    if span.kind == .comment {
                        storage.addAttribute(.font, value: EditorTypography.comment, range: intersection)
                    }
                }
            }
            storage.endEditing()
            decoratedRange = visible
        }
        nonisolated fileprivate static func displayLine(_ text: String) -> String {
            text.hasSuffix("\n") ? text : text + "\n"
        }
        func selectedLine(contentID: UUID) -> Int? {
            guard let textView, textView.window != nil, let current, current.readingContentID == contentID,
                !replacingText, !lineStarts.isEmpty
            else { return nil }
            let location = textView.selectedRange().location
            guard location != NSNotFound else { return nil }
            var lower = 0
            var upper = lineStarts.count
            while lower < upper {
                let mid = lower + (upper - lower) / 2
                if lineStarts[mid] <= location { lower = mid + 1 } else { upper = mid }
            }
            return lower > 0 ? lower : nil
        }

        /// Reuse the surface, never a prior tab's document. Retire its work and save its
        /// bookmark before removing text, including when the new read has not finished yet.
        fileprivate func bind(_ session: EditorReadingSession?, hasContent: Bool) {
            guard readingSession !== session || (!hasContent && latestRequestedID != nil) else { return }
            retirePresentation()
            readingSession = session
            session?.attach(self)
            guard let text = textView, let storage = text.textStorage else { return }
            replacingText = true
            text.diffDisplay = nil
            text.setSelectedRange(NSRange())
            if storage.length > 0 {
                storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: "")
            }
            ruler?.lineCount = 0
            ruler?.displayRows = nil
            ruler?.diffLines = nil
            surface?.updateDocumentHeight()
            if let scrollView { EditorSurface.scrollDocument(in: scrollView, to: .zero) }
            replacingText = false
            text.needsDisplay = true
            ruler?.needsDisplay = true
            surface?.needsDisplay = true
        }

        func saveReadingPosition() {
            if let readingSession, let current, let textView, let scrollView {
                let origin = scrollView.contentView.bounds.origin
                let anchor = ScrollAnchor.capture(lineStarts: lineStarts, y: origin.y)
                let rows = current.rows
                let hasSource =
                    rows.flatMap { $0.indices.contains(anchor.line) ? $0[anchor.line].line : nil } != nil
                let position = EditorReadingSession.Position(
                    text: readingSession.retainsSourceForMapping ? current.text : nil,
                    contentID: current.readingContentID ?? current.id,
                    anchor: anchor, hasSourceLine: hasSource, horizontalOffset: origin.x,
                    selection: textView.selectedRange(),
                    hadFocus: textView.window?.firstResponder === textView || textView.focusedWhenDetached,
                    navigationID: lastNavigation)
                readingSession.record(position, from: self)
            }
        }

        private func retirePresentation() {
            saveReadingPosition()
            preparationID = UUID()
            preparationTask?.cancel()
            preparationTask = nil
            applying = false
            readingSession?.detach(self)
            readingSession = nil
            pending = nil
            current = nil
            syntaxIndex = SyntaxSpanIndex([])
            lineStarts = [0]
            decoratedRange = nil
            relocatedLine = nil
            latestRequestedID = nil
            pendingNavigation = nil
            lastNavigation = nil
            textView?.afterVisibleDraw = nil
            onDisplayChange?(displayOwner, nil)
            onDisplayChange = nil
        }

        func disconnect() {
            retirePresentation()
            surface?.scrollBehavior.detach()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
            observer = nil
            resizeObserver = nil
            textView?.selectionEnded = nil
            textView = nil
            scrollView = nil
            ruler = nil
            surface = nil
        }
    }
}

@MainActor final class TrackingTextView: NSTextView {
    // This surface is left-aligned, unwrapped, and has fixed insets and line height. AppKit's
    // default origin lookup forces whole-document layout; the coordinator relocates the viewport
    // explicitly as the fixed-height scroll position crosses line boundaries.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }
    private(set) var focusedWhenDetached = false
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { focusedWhenDetached = window?.firstResponder === self }
        super.viewWillMove(toWindow: newWindow)
    }

    var afterVisibleDraw: (() -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let notify = afterVisibleDraw, dirtyRect.intersects(visibleRect),
            window?.isVisible == true, !isHiddenOrHasHiddenAncestor
        else { return }
        afterVisibleDraw = nil
        notify()
    }

    var isTrackingSelection = false
    var diffDisplay: (rows: [PresentedLine], lineStarts: [Int])?
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return super.writeSelection(to: pboard, type: type) }
        let range = selectedRange()
        guard range.length > 0, let textStorage, NSMaxRange(range) <= textStorage.length else { return false }
        let copied: String
        if let diffDisplay {
            copied = UnifiedProjection.copy(
                range: range, rows: diffDisplay.rows, lineStarts: diffDisplay.lineStarts)
        } else {
            copied = textStorage.mutableString.substring(with: range)
        }
        return pboard.setString(copied, forType: .string)
    }
    var onFocus: (@MainActor @Sendable () -> Void)?
    override func becomeFirstResponder() -> Bool {
        let focused = super.becomeFirstResponder()
        if focused { onFocus?() }
        return focused
    }

    var selectionEnded: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        onFocus?()
        isTrackingSelection = true
        super.mouseDown(with: event)
        isTrackingSelection = false
        selectionEnded?()
    }
}
