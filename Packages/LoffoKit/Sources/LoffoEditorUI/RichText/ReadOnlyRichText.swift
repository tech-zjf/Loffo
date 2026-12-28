import AppKit
import SwiftUI

/// A bounded paragraph, not a document editor. Its owner virtualizes the surrounding block list.
public struct ReadOnlyRichText: NSViewRepresentable {
    public let text: NSAttributedString
    public var wraps: Bool
    public var openLink: (URL) -> Void
    public var openRelativeLink: (String) -> Void

    public init(
        text: NSAttributedString,
        wraps: Bool = true,
        openLink: @escaping (URL) -> Void = { _ in },
        openRelativeLink: @escaping (String) -> Void = { _ in }
    ) {
        self.text = text
        self.wraps = wraps
        self.openLink = openLink
        self.openRelativeLink = openRelativeLink
    }

    public func makeNSView(context: Context) -> RichTextParagraphView {
        RichTextParagraphView()
    }

    public func updateNSView(_ view: RichTextParagraphView, context: Context) {
        view.openLink = openLink
        view.openRelativeLink = openRelativeLink
        view.update(text, wraps: wraps)
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: RichTextParagraphView, context: Context)
        -> CGSize?
    {
        nsView.measuredSize(width: proposal.width)
    }
}

@MainActor public final class RichTextParagraphView: NSTextView, NSTextViewDelegate {
    private let paragraphLayout = InlineCodeLayoutManager()
    private var wraps = true
    var openLink: (URL) -> Void = { _ in }
    var openRelativeLink: (String) -> Void = { _ in }

    init() {
        let storage = NSTextStorage()
        let container = NSTextContainer(
            size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(paragraphLayout)
        paragraphLayout.addTextContainer(container)
        paragraphLayout.usesFontLeading = false
        container.lineFragmentPadding = 0
        super.init(frame: .zero, textContainer: container)
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        textContainerInset = .zero
        isHorizontallyResizable = false
        isVerticallyResizable = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        allowsUndo = false
        focusRingType = .none
        linkTextAttributes = [:]
        delegate = self
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ text: NSAttributedString, wraps: Bool) {
        self.wraps = wraps
        guard let storage = textStorage, !storage.isEqual(to: text) else { return }
        // A style refinement keeps the same display coordinates and selection. A changed paragraph
        // is a new presentation; clamp its selection instead of retaining an invalid UTF-16 range.
        let selection = selectedRange()
        storage.setAttributedString(text)
        setSelectedRange(NSRange(location: min(selection.location, text.length), length: 0))
        if NSMaxRange(selection) <= text.length { setSelectedRange(selection) }
        invalidateIntrinsicContentSize()
    }

    public func measuredSize(width proposedWidth: CGFloat?) -> CGSize {
        guard let container = textContainer else { return .zero }
        let width = wraps ? max(1, proposedWidth ?? 10_000) : 1_000_000
        if container.size.width != width {
            container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        paragraphLayout.ensureLayout(for: container)
        let used = paragraphLayout.usedRect(for: container)
        return CGSize(
            width: wraps ? min(width, ceil(used.width)) : ceil(used.width), height: used.height)
    }

    public override func layout() {
        super.layout()
        // SwiftUI can measure several proposals before placing the view. Drawing and hit testing
        // must use the final bounds rather than whichever proposal happened to be measured last.
        if wraps, bounds.width > 0, let container = textContainer, container.size.width != bounds.width {
            container.size.width = bounds.width
            paragraphLayout.ensureLayout(for: container)
        }
    }

    public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL {
            openLink(url)
        } else if let relativePath = link as? String {
            openRelativeLink(relativePath)
        }
        return true
    }

    public override func copy(_ sender: Any?) {
        guard let storage = textStorage else { return }
        let value = InlineCodeDecoration.plainText(in: storage, range: selectedRange())
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
