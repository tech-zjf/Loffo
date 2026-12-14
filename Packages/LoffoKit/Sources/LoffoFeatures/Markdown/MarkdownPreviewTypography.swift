import AppKit
import LoffoDomain
import LoffoEditorUI
import SwiftUI

/// Values from designs/prototypes/markdown-preview-white-v1.html. CSS pixels map to macOS points;
/// backing pixels are supplied by the window's scale, not multiplied into these design values.
enum MarkdownPreviewPalette {
    static let paper = color(0xFFFFFF)
    static let ink = color(0x222329)
    static let heading = color(0x202127)
    static let muted = color(0x646770)
    static let accent = color(0xB94309)
    static let rule = color(0xE9E9ED)
    static let quoteRail = color(0xD9DBE1)
    static let codeInk = color(0x424654)
    static let inlineCodeFill = color(0xF3F3F6)
    static let codeFill = color(0xF8F8FA)
    static let codeHeader = color(0xF4F4F7)
    static let codeBorder = color(0xE7E7EC)
    static let tableHeader = color(0xF6F6F8)
    static let tableStripe = color(0xFCFCFD)

    static func native(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func color(_ hex: UInt32) -> Color { Color(nsColor: native(hex)) }
}

struct MarkdownPreviewLayout: Equatable {
    let width: CGFloat
    var horizontal: CGFloat { width <= 530 ? 30 : 54 }
    var top: CGFloat { 48 }
    var bottom: CGFloat { 92 }
    var maximumPaperWidth: CGFloat { 818 }
    var bodySize: CGFloat { 15 }
}

@MainActor struct MarkdownPreviewTypography {
    let size: CGFloat
    let lineHeight: CGFloat
    var weight: NSFont.Weight = .regular
    var tracking: CGFloat = 0
    var monospaced = false
    var color: UInt32 = 0x222329
    var codeSize: CGFloat?

    static let body = Self(size: 15, lineHeight: 27)
    static let list = body
    static let quote = Self(size: 15, lineHeight: 27, color: 0x646975)
    static let code = Self(size: 12, lineHeight: 22.2, monospaced: true, color: 0x424654)
    static let callout = Self(size: 13, lineHeight: 23.4, color: 0x535D6C)

    static func heading(level: Int) -> Self {
        let size: CGFloat =
            switch level {
            case 1: 34
            case 2: 23
            case 3: 19
            case 4: 16
            case 5: 14
            default: 13
            }
        let tracking: CGFloat =
            switch level {
            case 1: -1.15
            case 2: -0.55
            case 3: -0.25
            default: 0
            }
        return Self(
            size: size, lineHeight: size * 1.35, weight: level == 1 ? .bold : NSFont.Weight(0.35),
            tracking: tracking, color: level == 6 ? 0x646770 : 0x202127)
    }

    static func table(heading: Bool) -> Self {
        Self(
            size: 12, lineHeight: 19.8, weight: heading ? .semibold : .regular,
            color: heading ? 0x626672 : 0x222329, codeSize: 11)
    }

    var font: NSFont {
        monospaced
            ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    }

    func runFont(styles: MarkdownInlineStyle) -> NSFont {
        let code = styles.contains(.code)
        let pointSize = code ? codeSize ?? size * 0.84 : size
        let runWeight: NSFont.Weight = styles.contains(.strong) ? NSFont.Weight(0.35) : weight
        var runFont =
            code || monospaced
            ? NSFont.monospacedSystemFont(ofSize: pointSize, weight: runWeight)
            : NSFont.systemFont(ofSize: pointSize, weight: runWeight)
        if styles.contains(.emphasis) || styles.contains(.imageAlternative) {
            runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .italicFontMask)
        }
        return runFont
    }

    func attributed(_ content: [MarkdownInline], alignment: NSTextAlignment = .left) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        // AppKit aligns fixed-height fragments at the descender; CSS divides the extra leading.
        // Move glyphs to the centered CSS baseline while keeping the line box unchanged.
        let cssBaseline = (lineHeight - font.ascender + font.descender) / 2 + font.ascender
        let baselineOffset = lineHeight + font.descender.rounded() - cssBaseline
        for inline in content {
            let styles = inline.styles
            let code = styles.contains(.code)
            let pointSize = code ? codeSize ?? size * 0.84 : size
            let runFont = runFont(styles: styles)
            var attributes: [NSAttributedString.Key: Any] = [
                .font: runFont,
                .foregroundColor: MarkdownPreviewPalette.native(code ? 0x515466 : color),
                .kern: code ? 0 : tracking,
                .baselineOffset: baselineOffset,
            ]
            if styles.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.strikethroughColor] = MarkdownPreviewPalette.native(0xADB0B8)
                attributes[.foregroundColor] = MarkdownPreviewPalette.native(0x858791)
            }
            if let url = inline.destination {
                attributes[.link] = url
                attributes[.foregroundColor] = MarkdownPreviewPalette.native(0xB94309)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = MarkdownPreviewPalette.native(0xE9B69D)
            }
            let run = NSAttributedString(string: inline.text, attributes: attributes)
            result.append(
                code
                    ? InlineCodeDecoration.decorate(
                        run, fontSize: pointSize, fill: MarkdownPreviewPalette.native(0xF3F3F6),
                        border: MarkdownPreviewPalette.native(0xEAEAF0)) : run)
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byWordWrapping
        result.addAttribute(
            .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        return result
    }
}

struct MarkdownInlineText: View {
    let content: [MarkdownInline]
    var typography = MarkdownPreviewTypography.body
    var alignment: NSTextAlignment = .left
    @Environment(\.openURL) private var openURL

    var body: some View {
        let baseline = firstBaseline
        ReadOnlyRichText(
            text: typography.attributed(content, alignment: alignment), openLink: { openURL($0) }
        )
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.firstTextBaseline) { _ in baseline }
    }

    private var firstBaseline: CGFloat {
        let font = typography.font
        return (typography.lineHeight - font.ascender + font.descender) / 2 + font.ascender
    }
}
