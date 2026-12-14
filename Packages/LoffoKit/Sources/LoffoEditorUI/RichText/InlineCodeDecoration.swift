import AppKit
import CoreText

private enum InlineCodeAttributeKeys {
    static let padding = NSAttributedString.Key("Loffo.inlineCodePadding")
    static let fill = NSAttributedString.Key("Loffo.inlineCodeFill")
    static let border = NSAttributedString.Key("Loffo.inlineCodeBorder")
    static let height = NSAttributedString.Key("Loffo.inlineCodeHeight")
}

/// Code padding is a presentation attachment, never a mutation of the Markdown source. Copy strips
/// only marked padding; literal object-replacement characters in the document remain intact.
@MainActor public enum InlineCodeDecoration {
    fileprivate nonisolated static func horizontalPadding(fontSize: CGFloat) -> CGFloat {
        fontSize * 0.38 + 1
    }

    public static func decorate(_ text: NSAttributedString, fontSize: CGFloat, fill: NSColor, border: NSColor)
        -> NSAttributedString
    {
        let value = NSMutableAttributedString(string: "")
        let padding = NSTextAttachment()
        padding.attachmentCell = InlineCodePaddingCell(width: horizontalPadding(fontSize: fontSize))
        let spacer = NSMutableAttributedString(attachment: padding)
        if text.length > 0 {
            spacer.addAttributes(
                text.attributes(at: 0, effectiveRange: nil), range: NSRange(location: 0, length: 1))
        }
        spacer.addAttribute(
            InlineCodeAttributeKeys.padding, value: true,
            range: NSRange(location: 0, length: spacer.length))
        value.append(spacer)
        let joiner = NSMutableAttributedString(
            string: "\u{2060}", attributes: spacer.attributes(at: 0, effectiveRange: nil))
        joiner.removeAttribute(.attachment, range: NSRange(location: 0, length: 1))
        value.append(joiner)
        value.append(text)
        value.append(joiner)
        value.append(spacer)
        value.addAttributes(
            [
                InlineCodeAttributeKeys.fill: fill, InlineCodeAttributeKeys.border: border,
                InlineCodeAttributeKeys.height: fontSize * 1.5 + 2,
            ],
            range: NSRange(location: 0, length: value.length))
        return value
    }

    public static func plainText(in text: NSAttributedString, range: NSRange) -> String {
        guard range.location != NSNotFound, NSMaxRange(range) <= text.length else { return "" }
        var result = ""
        text.enumerateAttribute(InlineCodeAttributeKeys.padding, in: range) { padding, run, _ in
            if padding == nil { result += (text.string as NSString).substring(with: run) }
        }
        return result
    }
}

@MainActor private final class InlineCodePaddingCell: NSTextAttachmentCell {
    private let width: CGFloat
    init(width: CGFloat) {
        self.width = width
        super.init(textCell: "")
    }
    required init(coder: NSCoder) {
        width = CGFloat(coder.decodeDouble(forKey: "Loffo.inlineCodeWidth"))
        super.init(coder: coder)
    }
    override func encode(with coder: NSCoder) {
        super.encode(with: coder)
        coder.encode(Double(width), forKey: "Loffo.inlineCodeWidth")
    }
    override func cellSize() -> NSSize { NSSize(width: width, height: 1) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {}
}

@MainActor final class InlineCodeLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, let container = textContainers.first else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        storage.enumerateAttribute(InlineCodeAttributeKeys.fill, in: visible) { fill, range, _ in
            guard let fill = fill as? NSColor else { return }
            let border =
                storage.attribute(
                    InlineCodeAttributeKeys.border, at: range.location, effectiveRange: nil) as? NSColor
            let height =
                storage.attribute(
                    InlineCodeAttributeKeys.height, at: range.location, effectiveRange: nil) as? CGFloat ?? 20
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateEnclosingRects(
                forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                let box = NSRect(
                    x: rect.minX + origin.x, y: rect.midY - height / 2 + origin.y,
                    width: rect.width, height: height)
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
                fill.setFill()
                path.fill()
                border?.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

// Core Text documents immutable CTFont objects as safe to share across threads.
// Each layout object and its attributed string stay local to one measurement.
package struct InlineTextWidth: @unchecked Sendable {
    private let font: CTFont
    private let padding: CGFloat

    @MainActor package init(font: NSFont, inlineCode: Bool = false) {
        self.font = font as CTFont
        padding = inlineCode ? 2 * InlineCodeDecoration.horizontalPadding(fontSize: font.pointSize) : 0
    }

    package func measure(_ text: String) -> CGFloat {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .kern: 0])
        let line = CTLineCreateWithAttributedString(attributed)
        return CTLineGetTypographicBounds(line, nil, nil, nil) + padding
    }
}
