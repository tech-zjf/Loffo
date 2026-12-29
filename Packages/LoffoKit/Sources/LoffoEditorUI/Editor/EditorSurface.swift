import AppKit
import LoffoDesignSystem
import LoffoDomain

/// The gutter and scroll viewport are siblings. Horizontal scrolling can never expose glyphs
/// beneath line numbers, including after changing between reading and comparison widths.
@MainActor final class EditorSurface: NSView {
    let scroll: NSScrollView
    let scrollBehavior = LoffoScrollBehavior()
    let gutter = LineGutter()
    var onAppearanceChanged: (() -> Void)?
    var onViewportWidthChanged: ((CGFloat) -> Void)?
    var wrapsLines = false {
        didSet {
            gutter.wrapsLines = wrapsLines
            needsLayout = true
            needsDisplay = true
        }
    }
    var typography = EditorTypography.standard {
        didSet {
            gutter.typography = typography
            needsLayout = true
            needsDisplay = true
        }
    }
    var lineStarts: [Int] = [0] {
        didSet { gutter.lineStarts = lineStarts }
    }
    var gutterWidth: CGFloat {
        didSet { needsLayout = true }
    }
    var diffSide: CodeDiffSide? {
        didSet {
            gutter.diffSide = diffSide
            needsDisplay = true
        }
    }
    override var isFlipped: Bool { true }

    init(scroll: NSScrollView, gutterWidth: CGFloat) {
        self.scroll = scroll
        self.gutterWidth = gutterWidth
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = .init()
        scroll.contentView.wantsLayer = true
        scroll.contentView.layer?.masksToBounds = true
        gutter.scrollView = scroll
        gutter.wantsLayer = true
        gutter.layer?.masksToBounds = true
        addSubview(gutter)
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
        gutter.needsDisplay = true
        needsDisplay = true
    }

    override func draw(_ rect: NSRect) {
        NSColor(gutter.diffLines == nil ? LoffoPalette.surface : LoffoPalette.comparisonSurface).setFill()
        rect.fill()
        let wrapped = wrapsLines ? visibleWrappedRows() : nil
        DiffDecoration.draw(
            rows: gutter.displayRows, lines: gutter.diffLines, viewport: bounds, dirty: rect,
            scrollY: scroll.contentView.bounds.minY, gutterWidth: gutterWidth,
            lineHeight: typography.lineHeight, wrappedRows: wrapped)
    }

    override func layout() {
        super.layout()
        LoffoScrollAppearance.apply(to: scroll, behavior: scrollBehavior)
        let width = min(gutterWidth, bounds.width)
        gutter.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        let nextScrollWidth = max(0, bounds.width - width)
        let widthChanged = abs(scroll.frame.width - nextScrollWidth) > 0.5
        scroll.frame = NSRect(x: width, y: 0, width: nextScrollWidth, height: bounds.height)
        if wrapsLines && widthChanged {
            onViewportWidthChanged?(scroll.contentView.bounds.width)
        }
        updateDocumentHeight()
        needsDisplay = true
    }

    func updateDocumentHeight() {
        guard !wrapsLines, let text = scroll.documentView as? NSTextView else { return }
        let lineHeight = CGFloat(max(1, gutter.lineCount)) * typography.lineHeight
        let height = max(scroll.contentView.bounds.height, lineHeight + 2 * text.textContainerInset.height)
        guard abs(text.frame.height - height) > 0.5 else { return }
        text.setFrameSize(NSSize(width: text.frame.width, height: height))
    }

    func visibleWrappedRows() -> [WrappedRowSlice]? {
        guard wrapsLines,
            let text = scroll.documentView as? NSTextView,
            let manager = text.textLayoutManager,
            let content = manager.textContentManager,
            !lineStarts.isEmpty
        else { return nil }
        manager.textViewportLayoutController.layoutViewport()
        let scrollY = scroll.contentView.bounds.minY
        let viewportHeight = scroll.contentView.bounds.height
        let insetY = text.textContainerInset.height
        let startLocation =
            manager.textViewportLayoutController.viewportRange?.location
            ?? content.documentRange.location
        var slices: [WrappedRowSlice] = []
        let minVisibleY = scrollY - typography.lineHeight * 3
        let maxVisibleY = scrollY + viewportHeight + typography.lineHeight * 3
        manager.enumerateTextLayoutFragments(
            from: startLocation, options: [.ensuresLayout, .ensuresExtraLineFragment]
        ) { fragment in
            let frame = fragment.layoutFragmentFrame
            let docMinY = frame.minY + insetY
            let height = max(typography.lineHeight, ceil(frame.height))
            if docMinY > maxVisibleY { return false }
            if docMinY + height >= minVisibleY {
                let offset = content.offset(
                    from: content.documentRange.location, to: fragment.rangeInElement.location)
                let row = Self.rowIndex(forUTF16Offset: max(0, offset), lineStarts: lineStarts)
                let viewMinY = docMinY - scrollY
                if slices.last?.index == row {
                    let prev = slices[slices.count - 1]
                    slices[slices.count - 1].height = max(prev.height, (viewMinY + height) - prev.minY)
                } else {
                    slices.append(
                        WrappedRowSlice(index: row, minY: viewMinY, height: height))
                }
            }
            return true
        }
        return slices.isEmpty ? nil : slices
    }

    static func rowIndex(forUTF16Offset offset: Int, lineStarts: [Int]) -> Int {
        var low = 0
        var high = lineStarts.count
        while low < high {
            let mid = low + (high - low) / 2
            if lineStarts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    static func scrollDocument(in scroll: NSScrollView, to proposedOrigin: NSPoint) {
        let clip = scroll.contentView
        let target = NSRect(origin: proposedOrigin, size: clip.bounds.size)
        var origin = clip.constrainBoundsRect(target).origin
        if let frame = scroll.documentView?.frame {
            // Programmatic jumps end at the fixed-height document edge even if AppKit allows overscroll.
            let lastOrigin = max(frame.minY, frame.maxY - clip.bounds.height)
            origin.y = min(max(frame.minY, origin.y), lastOrigin)
        }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
    }
}

@MainActor final class LineGutter: NSView {
    weak var scrollView: NSScrollView?
    override var isFlipped: Bool { true }
    var diffLines: [DiffLine]?
    var displayRows: [PresentedLine]?
    var diffSide: CodeDiffSide?
    var lineCount = 0
    var wrapsLines = false
    var typography = EditorTypography.standard
    var lineStarts: [Int] = [0]
    /// 1-based line numbers carrying ephemeral review notes in this pane.
    var annotatedLines: Set<Int> = []

    override func draw(_ rect: NSRect) {
        guard let scroll = scrollView else { return }
        let top = scroll.contentView.bounds.minY
        let step = max(1, typography.lineHeight)
        let baselinePad = max(4, ((step - typography.gutterFontSize) / 2).rounded() + 3)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: typography.gutter,
            .foregroundColor: NSColor(LoffoPalette.secondary),
        ]
        let totalCount = displayRows?.count ?? diffLines?.count ?? lineCount
        let scale = max(1, typography.scale)

        func drawRow(line: Int, rowMinY: CGFloat) {
            guard line >= 0, line < totalCount else { return }
            let item: DiffLine?
            if let rows = displayRows {
                // A virtual heading deliberately has no source line; never fall back by raw index.
                item = rows[line].line
            } else {
                item = diffLines.flatMap { line < $0.count ? $0[line] : nil }
            }
            let textY = rowMinY + baselinePad - 4
            if displayRows?[line].heading != nil {
                guard diffSide == nil else { return }
                if line == 0 {
                    ("Old" as NSString).draw(
                        at: NSPoint(x: 20 * scale, y: textY), withAttributes: attributes)
                    ("New" as NSString).draw(
                        at: NSPoint(x: 58 * scale, y: textY), withAttributes: attributes)
                }
                return
            }
            if displayRows?[line].isPlaceholder == true { return }

            let noteLineNumber: Int? =
                if let item {
                    diffSide == .before ? item.oldNumber : (item.newNumber ?? item.oldNumber)
                } else {
                    line + 1
                }
            if let noteLineNumber, annotatedLines.contains(noteLineNumber) {
                let pip = NSRect(x: 4, y: rowMinY + (step - 8) / 2, width: 3.5, height: 8)
                NSColor(LoffoPalette.accent).setFill()
                NSBezierPath(roundedRect: pip, xRadius: 1.75, yRadius: 1.75).fill()
            }

            if let item {
                let color =
                    item.kind == .added
                    ? LoffoPalette.added
                    : item.kind == .removed ? LoffoPalette.removed : LoffoPalette.secondary
                var style = attributes
                style[.foregroundColor] = NSColor(color)
                let labels: [(String, Double)]
                switch diffSide {
                case .before:
                    labels = [
                        (item.oldNumber.map(String.init) ?? "", Double(bounds.width - 28)),
                        (item.kind == .removed ? "−" : "", Double(bounds.width - 6)),
                    ]
                case .after:
                    labels = [
                        (item.newNumber.map(String.init) ?? "", Double(bounds.width - 28)),
                        (item.kind == .added ? "+" : "", Double(bounds.width - 6)),
                    ]
                case nil:
                    let numColWidth = Double(bounds.width - 42) / 2
                    let symbol: String
                    switch item.kind {
                    case .added: symbol = "+"
                    case .removed: symbol = "−"
                    case .context: symbol = ""
                    }
                    labels = [
                        (item.oldNumber.map(String.init) ?? "", numColWidth),
                        (item.newNumber.map(String.init) ?? "", numColWidth * 2),
                        (symbol, Double(bounds.width - 6)),
                    ]
                }
                for (value, right) in labels where !value.isEmpty {
                    let label = value as NSString
                    label.draw(
                        at: NSPoint(x: right - label.size(withAttributes: style).width, y: textY),
                        withAttributes: style)
                }
                return
            }
            let label = String(line + 1) as NSString
            label.draw(
                at: NSPoint(
                    x: bounds.width - label.size(withAttributes: attributes).width - 12,
                    y: textY), withAttributes: attributes)
        }

        if wrapsLines, let surface = superview as? EditorSurface,
            let wrapped = surface.visibleWrappedRows()
        {
            for slice in wrapped {
                drawRow(line: slice.index, rowMinY: slice.minY)
            }
            return
        }

        let first = max(0, Int((top - 4) / step))
        let last = first + Int(bounds.height / step) + 2
        for line in first...last {
            if line >= totalCount { break }
            drawRow(line: line, rowMinY: 4 + CGFloat(line) * step - top)
        }
    }
}
