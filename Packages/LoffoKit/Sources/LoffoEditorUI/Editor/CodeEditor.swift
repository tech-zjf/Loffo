import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoProcessing
import OSLog
import SwiftUI

public struct CodeEditor: NSViewRepresentable {
    public static let softWrapMaximumLines = 15_000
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
        // Line height is fixed in unwrapped mode; size the scroll document explicitly instead of
        // asking TextKit to lay out every paragraph to discover its height.
        text.isVerticallyResizable = false
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.containerSize = text.maxSize
        text.textContainer?.widthTracksTextView = false
        scroll.documentView = text
        let metrics = EditorTypography.metrics(forSize: context.environment.loffoEditorFontSize)
        let surface = EditorSurface(
            scroll: scroll,
            gutterWidth: metrics.gutterWidth(isDiff: true, diffSide: diffSide != nil))
        surface.diffSide = diffSide
        surface.typography = metrics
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
        context.coordinator.textView?.contextMenuCallbacks = context.environment.loffoEditorContextMenu
        context.coordinator.textView?.onCommandClick = context.environment.loffoEditorCommandClick
        context.coordinator.textView?.setObscured(context.environment.loffoEditorObscured)
        context.coordinator.selectionChanged = context.environment.loffoEditorSelectionChanged
        context.coordinator.name(accessibilityName)
        context.coordinator.link(diffSide: diffSide, viewportLink: viewportLink)
        context.coordinator.updateDisplayPreferences(
            fontSize: context.environment.loffoEditorFontSize,
            softWrap: context.environment.loffoEditorSoftWrap && diffSide == nil,
            annotatedLines: context.environment.loffoEditorAnnotatedLines,
            findHighlights: context.environment.loffoEditorFindHighlights)
        context.coordinator.bind(readingSession, hasContent: presentation != nil)
        context.coordinator.onDisplayChange = onDisplayChange
        if let presentation { context.coordinator.submit(presentation, theme: syntaxTheme) }
        context.coordinator.navigate(navigation)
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
        private var typography = EditorTypography.standard
        private var requestedSoftWrap = false
        private var activeSoftWrap = false
        private var findHighlights: EditorFindHighlights?
        private var lastFindScrollRevision: UUID?
        fileprivate var selectionChanged: (@MainActor @Sendable (EditorSelectionContext?) -> Void)?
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
        private var selectionObserver: NSObjectProtocol?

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
            text.selectionContextProvider = { [weak self] clickedPoint in
                self?.buildSelectionContext(clickedPoint: clickedPoint)
            }
            text.lineClickContextProvider = { [weak self] clickedPoint in
                self?.buildLineClickContext(clickedPoint: clickedPoint)
            }
            text.selectionEnded = { [weak self] in
                self?.drain()
                self?.applyNavigationIfReady()
                self?.publishSelectionContext()
            }
            surface.onAppearanceChanged = { [weak self] in
                guard let self else { return }
                self.decoratedRange = nil
                self.decorate()
                self.textView?.needsDisplay = true
            }
            surface.onViewportWidthChanged = { [weak self] width in
                self?.syncWrappedContainerWidth(width)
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
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.activeSoftWrap {
                        self.syncWrappedContainerWidth(scroll.contentView.bounds.width)
                    }
                    self.decorate()
                    self.ruler?.needsDisplay = true
                    self.surface?.needsDisplay = true
                }
            }
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification,
                object: text, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.replacingText else { return }
                    self.publishSelectionContext()
                }
            }
        }

        fileprivate func updateDisplayPreferences(
            fontSize: CGFloat, softWrap: Bool, annotatedLines: Set<Int>,
            findHighlights incomingFind: EditorFindHighlights?
        ) {
            let nextMetrics = EditorTypography.metrics(forSize: fontSize)
            let metricsChanged = nextMetrics != typography
            let wrapRequestedChanged = requestedSoftWrap != softWrap
            requestedSoftWrap = softWrap
            let effectiveWrap = softWrap && lineStarts.count <= CodeEditor.softWrapMaximumLines
            let wrapModeChanged = effectiveWrap != activeSoftWrap
            let preservedTopRow =
                (metricsChanged || wrapModeChanged)
                ? topVisibleLogicalRow(using: typography.lineHeight) : nil

            if metricsChanged {
                typography = nextMetrics
                surface?.typography = nextMetrics
                if let current {
                    surface?.gutterWidth = nextMetrics.gutterWidth(
                        isDiff: current.diff != nil || current.rows != nil, diffSide: diffSide != nil)
                }
            }

            if ruler?.annotatedLines != annotatedLines {
                ruler?.annotatedLines = annotatedLines
                ruler?.needsDisplay = true
            }

            if wrapModeChanged || wrapRequestedChanged {
                applySoftWrapMode(effectiveWrap)
            }

            let findChanged = findHighlights != incomingFind
            findHighlights = incomingFind
            if metricsChanged {
                applyParagraphMetricsToStorage()
            }
            if let preservedTopRow, preservedTopRow > 0 {
                scrollToLogicalRow(preservedTopRow)
            }
            if metricsChanged || findChanged || wrapModeChanged {
                decoratedRange = nil
                decorate()
                textView?.needsDisplay = true
                ruler?.needsDisplay = true
                surface?.needsDisplay = true
            }
            if let incomingFind,
                let sideFind = incomingFind.resolved(for: diffSide),
                sideFind.activeIndex != nil,
                sideFind.scrollRevision != lastFindScrollRevision
            {
                scrollToActiveFindMatch(incomingFind)
            }
        }

        private func topVisibleLogicalRow(using lineHeight: CGFloat) -> Int? {
            guard current != nil, let text = textView, let scroll = scrollView, !lineStarts.isEmpty
            else { return nil }
            let scrollY = scroll.contentView.bounds.minY
            guard scrollY > 1 else { return 0 }
            if activeSoftWrap, let wrapped = surface?.visibleWrappedRows() {
                if let firstVisible = wrapped.first(where: { $0.minY + $0.height > 2 }) {
                    return min(max(0, firstVisible.index), lineStarts.count - 1)
                }
            }
            let step = max(1, lineHeight)
            let row = Int(max(0, scrollY - text.textContainerInset.height) / step)
            return min(max(0, row), lineStarts.count - 1)
        }

        private func captureScrollAnchor(scrollY: Double) -> ScrollAnchor {
            if activeSoftWrap, let wrapped = surface?.visibleWrappedRows(),
                let firstVisible = wrapped.first(where: { $0.minY + $0.height > 2 })
            {
                let intra = max(0, -Double(firstVisible.minY))
                return ScrollAnchor.captureWrapped(
                    line: firstVisible.index, lineStarts: lineStarts, intraLine: intra)
            }
            return ScrollAnchor.capture(
                lineStarts: lineStarts, y: scrollY, lineHeight: Double(typography.lineHeight))
        }

        private func scrollToLogicalRow(_ row: Int, intraLineOffset: CGFloat = 0) {
            guard let text = textView, let scroll = scrollView, !lineStarts.isEmpty else { return }
            let clamped = min(max(0, row), lineStarts.count - 1)
            if activeSoftWrap,
                let manager = text.textLayoutManager,
                let content = manager.textContentManager,
                let location = content.location(
                    content.documentRange.location, offsetBy: lineStarts[clamped])
            {
                let end = content.location(location, offsetBy: 1) ?? content.documentRange.endLocation
                if let range = NSTextRange(location: location, end: end) {
                    manager.ensureLayout(for: range)
                }
                var targetY: CGFloat?
                manager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { fragment in
                    targetY = fragment.layoutFragmentFrame.minY + text.textContainerInset.height
                    return false
                }
                if let targetY {
                    EditorSurface.scrollDocument(
                        in: scroll,
                        to: NSPoint(
                            x: 0,
                            y: max(0, targetY - text.textContainerInset.height + max(0, intraLineOffset))))
                }
            } else {
                var origin = scroll.contentView.bounds.origin
                origin.y = max(0, CGFloat(clamped) * typography.lineHeight + max(0, intraLineOffset))
                EditorSurface.scrollDocument(in: scroll, to: origin)
            }
        }

        private func applySoftWrapMode(_ enabled: Bool) {
            guard activeSoftWrap != enabled, let text = textView, let scroll = scrollView else { return }
            activeSoftWrap = enabled
            text.wrapsLines = enabled
            surface?.wrapsLines = enabled
            if enabled {
                let width = max(120, scroll.contentView.bounds.width)
                scroll.hasHorizontalScroller = false
                text.isHorizontallyResizable = false
                text.isVerticallyResizable = true
                text.minSize = NSSize(width: width, height: 0)
                text.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
                text.setFrameSize(NSSize(width: width, height: text.frame.height))
                text.textContainer?.widthTracksTextView = true
                text.textContainer?.lineBreakMode = .byWordWrapping
                text.textContainer?.containerSize = NSSize(
                    width: max(40, width - 2 * text.textContainerInset.width),
                    height: .greatestFiniteMagnitude)
                var origin = scroll.contentView.bounds.origin
                origin.x = 0
                EditorSurface.scrollDocument(in: scroll, to: origin)
                text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            } else {
                scroll.hasHorizontalScroller = true
                text.isHorizontallyResizable = true
                text.isVerticallyResizable = false
                text.minSize = NSSize(width: 0, height: 0)
                text.maxSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                text.textContainer?.widthTracksTextView = false
                text.textContainer?.lineBreakMode = .byClipping
                text.textContainer?.containerSize = text.maxSize
                surface?.updateDocumentHeight()
                relocatedLine = nil
                relocateViewport()
            }
            decoratedRange = nil
            decorate()
            text.needsDisplay = true
            ruler?.needsDisplay = true
            surface?.needsDisplay = true
        }

        private func syncWrappedContainerWidth(_ clipWidth: CGFloat) {
            guard activeSoftWrap, let text = textView else { return }
            let width = max(120, clipWidth)
            guard abs(text.frame.width - width) > 0.5 else { return }
            text.minSize = NSSize(width: width, height: 0)
            text.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            text.setFrameSize(NSSize(width: width, height: text.frame.height))
            text.textContainer?.containerSize = NSSize(
                width: max(40, width - 2 * text.textContainerInset.width),
                height: .greatestFiniteMagnitude)
            text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            decoratedRange = nil
        }

        private func applyParagraphMetricsToStorage() {
            guard let text = textView, let storage = text.textStorage, storage.length > 0 else { return }
            replacingText = true
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = typography.lineHeight
            paragraph.maximumLineHeight = typography.lineHeight
            storage.beginEditing()
            storage.addAttribute(
                .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
            storage.addAttribute(
                .font, value: typography.code, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
            replacingText = false
            surface?.updateDocumentHeight()
            relocatedLine = nil
            relocateViewport()
        }

        private func scrollToActiveFindMatch(_ highlights: EditorFindHighlights) {
            guard let current,
                (current.readingContentID ?? current.id) == highlights.contentID,
                let sideHighlights = highlights.resolved(for: diffSide),
                let index = sideHighlights.activeIndex,
                sideHighlights.matches.indices.contains(index),
                let text = textView, let scroll = scrollView,
                let storage = text.textStorage
            else { return }
            lastFindScrollRevision = sideHighlights.scrollRevision
            let match = sideHighlights.matches[index]
            guard match.location >= 0, NSMaxRange(match) <= storage.length else { return }
            text.setSelectedRange(match)
            let row = EditorSurface.rowIndex(forUTF16Offset: match.location, lineStarts: lineStarts)
            let clip = scroll.contentView.bounds
            if activeSoftWrap, let manager = text.textLayoutManager, let content = manager.textContentManager,
                let loc = content.location(content.documentRange.location, offsetBy: match.location),
                let endLoc = content.location(loc, offsetBy: max(1, match.length)),
                let textRange = NSTextRange(location: loc, end: endLoc)
            {
                manager.ensureLayout(for: textRange)
                var targetY: CGFloat?
                manager.enumerateTextLayoutFragments(from: loc, options: [.ensuresLayout]) { fragment in
                    targetY = fragment.layoutFragmentFrame.minY + text.textContainerInset.height
                    return false
                }
                if let y = targetY {
                    var origin = clip.origin
                    if y < clip.minY + typography.lineHeight || y > clip.maxY - typography.lineHeight * 2 {
                        origin.y = max(0, y - clip.height * 0.35)
                        EditorSurface.scrollDocument(in: scroll, to: origin)
                    }
                }
            } else {
                let rowY = CGFloat(row) * typography.lineHeight
                var origin = clip.origin
                if rowY < clip.minY + typography.lineHeight
                    || rowY + typography.lineHeight > clip.maxY - typography.lineHeight
                {
                    origin.y = max(0, rowY - clip.height * 0.35)
                }
                let columnChars = max(0, match.location - lineStarts[row])
                let charAdvance = typography.fontSize * 0.602
                let approxX = text.textContainerInset.width + CGFloat(columnChars) * charAdvance
                let approxEnd = approxX + CGFloat(max(1, match.length)) * charAdvance
                if approxEnd > clip.maxX - 32 || approxX < clip.minX + 16 {
                    origin.x = max(0, approxX - 64)
                }
                if origin != clip.origin {
                    EditorSurface.scrollDocument(in: scroll, to: origin)
                }
            }
            decoratedRange = nil
            decorate()
            text.needsDisplay = true
            ruler?.needsDisplay = true
            surface?.needsDisplay = true
        }

        private func buildSelectionContext(clickedPoint: NSPoint?) -> EditorSelectionContext? {
            guard let text = textView, let storage = text.textStorage, let current, !lineStarts.isEmpty
            else { return nil }
            var range = text.selectedRange()
            if range.length == 0, let clickedPoint {
                let row: Int
                if activeSoftWrap {
                    let hitOffset = min(
                        max(0, text.characterIndexForInsertion(at: clickedPoint)), storage.length)
                    row = EditorSurface.rowIndex(forUTF16Offset: hitOffset, lineStarts: lineStarts)
                } else {
                    row = min(
                        max(
                            0,
                            Int((clickedPoint.y - text.textContainerInset.height) / typography.lineHeight)
                        ),
                        lineStarts.count - 1)
                }
                let start = lineStarts[row]
                let end = row + 1 < lineStarts.count ? lineStarts[row + 1] : storage.length
                range = NSRange(location: start, length: max(0, end - start))
            } else if range.length == 0 {
                let row = EditorSurface.rowIndex(
                    forUTF16Offset: min(max(0, range.location), storage.length),
                    lineStarts: lineStarts)
                let start = lineStarts[row]
                let end = row + 1 < lineStarts.count ? lineStarts[row + 1] : storage.length
                range = NSRange(location: start, length: max(0, end - start))
            }
            guard range.location != NSNotFound, range.location <= storage.length else { return nil }
            let clampedEnd = min(storage.length, NSMaxRange(range))
            let startRow = EditorSurface.rowIndex(forUTF16Offset: range.location, lineStarts: lineStarts)
            let endOffset = clampedEnd > range.location ? clampedEnd - 1 : range.location
            var endRow = EditorSurface.rowIndex(forUTF16Offset: endOffset, lineStarts: lineStarts)
            if clampedEnd > range.location,
                endRow > startRow,
                lineStarts[endRow] == clampedEnd
            {
                endRow -= 1
            }

            let isDiff = current.diff != nil || current.rows != nil
            let startLineNum = logicalLineNumber(forDisplayRow: startRow, fallback: startRow + 1)
            let endLineNum = logicalLineNumber(forDisplayRow: endRow, fallback: endRow + 1)

            let snippet: String
            var allRemovedInUnified = false
            if let rows = current.rows {
                var linesOut: [String] = []
                var sawCodeLine = false
                var onlyRemoved = true
                for idx in startRow...min(endRow, rows.count - 1) {
                    if let heading = rows[idx].heading {
                        linesOut.append(heading)
                    } else if let diffLine = rows[idx].line {
                        sawCodeLine = true
                        if diffLine.kind != .removed { onlyRemoved = false }
                        let prefix: String =
                            switch diffLine.kind {
                            case .added: "+ "
                            case .removed: "- "
                            case .context: "  "
                            }
                        let body =
                            diffLine.text.last?.isNewline == true
                            ? String(diffLine.text.dropLast()) : diffLine.text
                        linesOut.append(isDiff && diffSide == nil ? prefix + body : body)
                    }
                }
                allRemovedInUnified = diffSide == nil && sawCodeLine && onlyRemoved
                snippet = linesOut.joined(separator: "\n")
            } else {
                let fullStart = lineStarts[startRow]
                let fullEnd = endRow + 1 < lineStarts.count ? lineStarts[endRow + 1] : storage.length
                var raw = storage.mutableString.substring(
                    with: NSRange(location: fullStart, length: max(0, fullEnd - fullStart)))
                if raw.last?.isNewline == true { raw.removeLast() }
                snippet = raw
            }

            return EditorSelectionContext(
                startLine: min(startLineNum, endLineNum),
                endLine: max(startLineNum, endLineNum),
                selectedText: snippet,
                isDiff: isDiff,
                diffSide: diffSide,
                preferBefore: diffSide == .before || allRemovedInUnified)
        }

        private func buildLineClickContext(clickedPoint: NSPoint) -> EditorLineClickHit? {
            guard let text = textView, let storage = text.textStorage, !lineStarts.isEmpty else {
                return nil
            }
            let total = storage.length
            guard total > 0 else { return nil }
            let hitIndex = min(max(0, text.characterIndexForInsertion(at: clickedPoint)), total)
            let row = EditorSurface.rowIndex(forUTF16Offset: hitIndex, lineStarts: lineStarts)
            if let rows = current?.rows, rows.indices.contains(row), rows[row].heading != nil {
                return nil
            }
            let start = lineStarts[row]
            let end = row + 1 < lineStarts.count ? lineStarts[row + 1] : total
            var raw = storage.mutableString.substring(
                with: NSRange(location: start, length: max(0, end - start)))
            if raw.last?.isNewline == true { raw.removeLast() }
            let rawCol = min(max(0, hitIndex - start), (raw as NSString).length)

            var codeText = raw
            var codeCol = rawCol
            var docPrefixOffset = 0
            // Unified diff text storage prepends a 2-unit gutter marker (`"+ "`, `"- "`, `"  "`).
            if current?.rows != nil, diffSide == nil,
                raw.hasPrefix("+ ") || raw.hasPrefix("- ") || raw.hasPrefix("  ")
            {
                codeText = String(raw.dropFirst(2))
                codeCol = max(0, rawCol - 2)
                docPrefixOffset = 2
            }

            let lineNum = logicalLineNumber(forDisplayRow: row, fallback: row + 1)
            let tokenRange = Self.clickableTokenRange(in: codeText, columnUTF16: codeCol).map {
                NSRange(location: start + docPrefixOffset + $0.location, length: $0.length)
            }
            return EditorLineClickHit(
                lineNumber: lineNum,
                lineText: codeText,
                columnUTF16: codeCol,
                tokenDocumentRange: tokenRange)
        }

        private static func clickableTokenRange(in line: String, columnUTF16: Int) -> NSRange? {
            let ns = line as NSString
            let len = ns.length
            guard len > 0 else { return nil }
            let col = min(max(0, columnUTF16), len - 1)
            func isClickableUnit(_ u: unichar) -> Bool {
                if u <= 0x20 { return false }
                let delimiters: Set<unichar> = [
                    0x22, 0x27, 0x60, 0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D,
                    0x3C, 0x3E, 0x2C, 0x3B, 0x3D, 0x2B, 0x2A, 0x21, 0x3F, 0x7C, 0x26,
                ]
                return !delimiters.contains(u)
            }
            guard isClickableUnit(ns.character(at: col)) else { return nil }
            var left = col
            while left > 0, isClickableUnit(ns.character(at: left - 1)) { left -= 1 }
            var right = col + 1
            while right < len, isClickableUnit(ns.character(at: right)) { right += 1 }
            let width = right - left
            guard width >= 2, width <= 200 else { return nil }
            return NSRange(location: left, length: width)
        }

        private func logicalLineNumber(forDisplayRow row: Int, fallback: Int) -> Int {
            if let rows = current?.rows, rows.indices.contains(row), let line = rows[row].line {
                if diffSide == .before { return line.oldNumber ?? line.newNumber ?? fallback }
                return line.newNumber ?? line.oldNumber ?? fallback
            }
            if let lines = current?.diff?.lines, lines.indices.contains(row) {
                let line = lines[row]
                if diffSide == .before { return line.oldNumber ?? line.newNumber ?? fallback }
                return line.newNumber ?? line.oldNumber ?? fallback
            }
            return fallback
        }

        private func publishSelectionContext() {
            guard let selectionChanged else { return }
            guard let text = textView, text.selectedRange().length > 0 else {
                selectionChanged(nil)
                return
            }
            selectionChanged(buildSelectionContext(clickedPoint: nil))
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
            let targetRow = request.resolvedDisplayRow(in: current)
            let clampedRow = min(max(0, targetRow), max(0, lineStarts.count - 1))
            if activeSoftWrap,
                let manager = textView.textLayoutManager,
                let content = manager.textContentManager,
                let location = content.location(
                    content.documentRange.location, offsetBy: lineStarts[clampedRow])
            {
                let end = content.location(location, offsetBy: 1) ?? content.documentRange.endLocation
                if let range = NSTextRange(location: location, end: end) {
                    manager.ensureLayout(for: range)
                }
                var targetY: CGFloat?
                manager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { fragment in
                    targetY = fragment.layoutFragmentFrame.minY + textView.textContainerInset.height
                    return false
                }
                if let targetY {
                    var origin = scrollView.contentView.bounds.origin
                    origin.y = max(0, targetY - 8)
                    EditorSurface.scrollDocument(in: scrollView, to: origin)
                }
            } else {
                var origin = scrollView.contentView.bounds.origin
                origin.y = CGFloat(clampedRow) * typography.lineHeight
                EditorSurface.scrollDocument(in: scrollView, to: origin)
            }
            textView.needsDisplay = true
            ruler?.needsDisplay = true
            surface?.needsDisplay = true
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
            let capturedAnchor = captureScrollAnchor(scrollY: scrollY)
            let lineHeight = Double(typography.lineHeight)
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
                                try savedPosition.mapped(
                                    to: next, lineStarts: index.lineStarts, lineHeight: lineHeight)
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
                            let position = try savedPosition?.mapped(
                                to: next, lineStarts: index.lineStarts, lineHeight: lineHeight)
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
                        self.apply(
                            next, patch: patch,
                            restoredLine: capturedAnchor.restoredLine(
                                lineStarts: index.lineStarts, patch: patch),
                            restoredIntraLine: capturedAnchor.intraLine,
                            restoredY: capturedAnchor.restoredY(
                                lineStarts: index.lineStarts, patch: patch, lineHeight: lineHeight),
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
                    if let highlights = self.findHighlights,
                        let sideFind = highlights.resolved(for: self.diffSide),
                        sideFind.activeIndex != nil,
                        sideFind.scrollRevision != self.lastFindScrollRevision
                    {
                        self.scrollToActiveFindMatch(highlights)
                    }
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
            _ next: CodePresentation, patch: TextPatch,
            restoredLine: Int, restoredIntraLine: Double,
            restoredY: Double, capturedY: Double, starts: [Int],
            index: SyntaxSpanIndex, restoration: EditorReadingSession.Restoration?
        ) {
            let interval = signposter.beginInterval("presentationApplied")
            defer { signposter.endInterval("presentationApplied", interval) }
            guard let text = textView, let storage = text.textStorage else { return }
            let selection = text.selectedRange()
            var scroll = scrollView?.contentView.bounds.origin ?? .zero
            let shouldRestoreScroll = abs(Double(scroll.y) - capturedY) < 0.5
            // If the user scrolled while a patch was computed, do not undo that input.
            if shouldRestoreScroll {
                scroll.y = restoration?.origin.y ?? CGFloat(restoredY)
            }
            // Establish the document extent before changing the text storage. Otherwise TextKit
            // may lay out every paragraph while the document still has its old viewport-sized frame.
            replacingText = true
            let shouldWrap = requestedSoftWrap && starts.count <= CodeEditor.softWrapMaximumLines
            if shouldWrap != activeSoftWrap {
                applySoftWrapMode(shouldWrap)
            }
            ruler?.lineCount = starts.count
            surface?.lineStarts = starts
            surface?.updateDocumentHeight()
            storage.beginEditing()
            let changesText = patch.range.length > 0 || !patch.replacement.isEmpty
            if changesText { storage.replaceCharacters(in: patch.range, with: patch.replacement) }
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = typography.lineHeight
            paragraph.maximumLineHeight = typography.lineHeight
            if changesText {
                storage.setAttributes(
                    [
                        .font: typography.code,
                        .foregroundColor: syntaxTheme.nsForeground,
                        .paragraphStyle: paragraph,
                    ], range: NSRange(location: patch.range.location, length: patch.replacementUTF16Length))
            }
            text.diffDisplay = next.rows.map { (rows: $0, lineStarts: starts) }
            let isDiffMode = next.diff != nil || next.rows != nil
            let modeChanged = ((current?.diff != nil || current?.rows != nil) != isDiffMode)
            surface?.gutterWidth = typography.gutterWidth(isDiff: isDiffMode, diffSide: diffSide != nil)
            surface?.diffSide = diffSide
            if let restoration { scroll.x = restoration.origin.x } else if modeChanged { scroll.x = 0 }
            if activeSoftWrap { scroll.x = 0 }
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
            if restoration != nil || activeSoftWrap {
                // Resolve the new gutter and clip dimensions before TextKit estimates the restored fragment.
                surface?.needsLayout = true
                surface?.layoutSubtreeIfNeeded()
                if activeSoftWrap, let scrollView {
                    syncWrappedContainerWidth(scrollView.contentView.bounds.width)
                }
                text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            }
            if let scrollView {
                if activeSoftWrap && shouldRestoreScroll {
                    let targetRow = restoration?.line ?? restoredLine
                    let targetIntra = restoration?.intraLine ?? restoredIntraLine
                    scrollToLogicalRow(targetRow, intraLineOffset: CGFloat(targetIntra))
                } else {
                    EditorSurface.scrollDocument(in: scrollView, to: scroll)
                }
            }
            ruler?.needsDisplay = true
            surface?.needsDisplay = true
            relocateViewport()
            text.textLayoutManager?.textViewportLayoutController.layoutViewport()
            decorate()
        }
        private func relocateViewport() {
            guard !activeSoftWrap, !relocating, let text = textView, let scroll = scrollView,
                let manager = text.textLayoutManager, let content = manager.textContentManager
            else { return }
            let step = max(1, typography.lineHeight)
            let line = min(
                lineStarts.count - 1,
                max(
                    0,
                    Int((scroll.contentView.bounds.minY - text.textContainerInset.height) / step)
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
            guard let text = textView, let current, let scroll = scrollView,
                let storage = text.textStorage
            else { return }
            let first: Int
            let next: Int
            if activeSoftWrap,
                let manager = text.textLayoutManager,
                let content = manager.textContentManager,
                let viewportRange = manager.textViewportLayoutController.viewportRange
            {
                let startOff = max(
                    0, content.offset(from: content.documentRange.location, to: viewportRange.location))
                let endOff = max(
                    startOff,
                    content.offset(from: content.documentRange.location, to: viewportRange.endLocation))
                first = max(0, EditorSurface.rowIndex(forUTF16Offset: startOff, lineStarts: lineStarts) - 2)
                next = min(
                    lineStarts.count,
                    EditorSurface.rowIndex(forUTF16Offset: endOff, lineStarts: lineStarts) + 4)
            } else {
                // The clip can resize before TextKit updates viewportRange. Fixed-height line starts
                // describe the new visible area immediately, including partially visible edge lines.
                let step = max(1, typography.lineHeight)
                let bounds = scroll.contentView.bounds
                let top = max(0, bounds.minY - text.textContainerInset.height)
                let bottom = max(0, bounds.maxY - text.textContainerInset.height)
                first = min(lineStarts.count - 1, Int(top / step))
                next = min(lineStarts.count, Int(bottom / step) + 2)
            }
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
            let contentID = current.readingContentID ?? current.id
            let activeFind =
                findHighlights?.contentID == contentID
                ? findHighlights?.resolved(for: diffSide) : nil
            storage.beginEditing()
            for range in dirty where range.length > 0 {
                storage.addAttribute(.font, value: typography.code, range: range)
                storage.addAttribute(.foregroundColor, value: syntaxTheme.nsForeground, range: range)
                storage.removeAttribute(.backgroundColor, range: range)

                // 1. Word-level inline diff highlights (strictly within visible rows).
                let startRow = EditorSurface.rowIndex(forUTF16Offset: range.location, lineStarts: lineStarts)
                let endRow = min(
                    lineStarts.count - 1,
                    EditorSurface.rowIndex(
                        forUTF16Offset: max(range.location, NSMaxRange(range) - 1), lineStarts: lineStarts))
                if startRow <= endRow {
                    for rowIdx in startRow...endRow {
                        guard let diffLine = current.diffLine(atRow: rowIdx),
                            diffLine.kind != .context,
                            !diffLine.inlineChanges.isEmpty
                        else {
                            continue
                        }
                        let rowStart = lineStarts[rowIdx]
                        let rowEnd =
                            rowIdx + 1 < lineStarts.count
                            ? min(lineStarts[rowIdx + 1], storage.length)
                            : storage.length
                        let rowBounds = NSRange(location: rowStart, length: max(0, rowEnd - rowStart))
                        let wordColor = NSColor(
                            diffLine.kind == .added
                                ? LoffoPalette.addedWordBackground : LoffoPalette.removedWordBackground)
                        for span in diffLine.inlineChanges where span.length > 0 {
                            let docSpan = NSIntersectionRange(
                                NSRange(location: rowStart + span.location, length: span.length),
                                rowBounds)
                            let intersection = NSIntersectionRange(docSpan, range)
                            if intersection.length > 0, NSMaxRange(intersection) <= storage.length {
                                storage.addAttribute(.backgroundColor, value: wordColor, range: intersection)
                            }
                        }
                    }
                }

                // 2. Syntax foreground colors.
                for span in syntaxIndex.intersecting(range, storageLength: storage.length) {
                    let intersection = NSIntersectionRange(span.range, range)
                    let color = syntaxTheme.nsColor(for: span.kind)
                    storage.addAttribute(.foregroundColor, value: color, range: intersection)
                    if span.kind == .comment {
                        storage.addAttribute(.font, value: typography.comment, range: intersection)
                    }
                }

                // 3. In-file Find match highlights (binary-searched to visible range).
                if let activeFind, !activeFind.matches.isEmpty {
                    let matches = activeFind.matches
                    var low = 0
                    var high = matches.count
                    while low < high {
                        let mid = low + (high - low) / 2
                        if NSMaxRange(matches[mid]) <= range.location {
                            low = mid + 1
                        } else {
                            high = mid
                        }
                    }
                    var idx = low
                    let normalFill = NSColor(LoffoPalette.findMatchBackground)
                    let activeFill = NSColor(LoffoPalette.findActiveMatchBackground)
                    while idx < matches.count, matches[idx].location < NSMaxRange(range) {
                        let intersection = NSIntersectionRange(matches[idx], range)
                        if intersection.length > 0, NSMaxRange(intersection) <= storage.length {
                            let isActive = activeFind.activeIndex == idx
                            storage.addAttribute(
                                .backgroundColor, value: isActive ? activeFill : normalFill,
                                range: intersection)
                        }
                        idx += 1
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
            surface?.lineStarts = [0]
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
                let anchor = captureScrollAnchor(scrollY: Double(origin.y))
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
            surface?.onAppearanceChanged = nil
            surface?.onViewportWidthChanged = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
            if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
            observer = nil
            resizeObserver = nil
            selectionObserver = nil
            textView?.clearCommandHoverAffordance()
            textView?.selectionEnded = nil
            textView?.selectionContextProvider = nil
            textView?.lineClickContextProvider = nil
            textView?.onCommandClick = nil
            textView = nil
            scrollView = nil
            ruler = nil
            surface = nil
        }
    }
}
