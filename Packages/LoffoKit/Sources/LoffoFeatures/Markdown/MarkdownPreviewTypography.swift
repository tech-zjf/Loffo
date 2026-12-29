import AppKit
import LoffoDomain
import LoffoEditorUI
import SwiftUI

/// Values from designs/prototypes/markdown-preview-white-v1.html with paired dark-mode tokens.
/// CSS pixels map to macOS points; backing pixels are supplied by the window's scale.
enum MarkdownPreviewPalette {
    static let paper = adaptiveColor(0xFFFFFF, dark: 0x15161A)
    static let ink = adaptiveColor(0x222329, dark: 0xE6E9F0)
    static let heading = adaptiveColor(0x202127, dark: 0xF2F4F8)
    static let muted = adaptiveColor(0x646770, dark: 0x9399A6)
    static let accent = adaptiveColor(0xB94309, dark: 0xFF7B3A)
    static let rule = adaptiveColor(0xE9E9ED, dark: 0x282B33)
    static let quoteRail = adaptiveColor(0xD9DBE1, dark: 0x3A3F4B)
    static let codeInk = adaptiveColor(0x424654, dark: 0xCBD1DC)
    static let inlineCodeFill = adaptiveColor(0xF3F3F6, dark: 0x22252D)
    static let codeFill = adaptiveColor(0xF8F8FA, dark: 0x1B1D23)
    static let codeHeader = adaptiveColor(0xF4F4F7, dark: 0x20232B)
    static let codeBorder = adaptiveColor(0xE7E7EC, dark: 0x2B2F3A)
    static let tableHeader = adaptiveColor(0xF6F6F8, dark: 0x1F222A)
    static let tableStripe = adaptiveColor(0xFCFCFD, dark: 0x181A20)
    static let tableCell = adaptiveColor(0xFFFFFF, dark: 0x15161A)
    static let tableBorder = adaptiveColor(0xE5E6EB, dark: 0x2B2F3A)
    static let tableColumnRule = adaptiveColor(0xF0F0F3, dark: 0x242832)
    static let tableRowRule = adaptiveColor(0xEEEEF2, dark: 0x242832)

    static func native(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func adaptiveNative(_ light: UInt32, dark: UInt32) -> NSColor {
        let lightColor = native(light)
        let darkColor = native(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    static func color(_ hex: UInt32) -> Color { Color(nsColor: native(hex)) }
    static func adaptiveColor(_ light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: adaptiveNative(light, dark: dark))
    }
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
    var darkColor: UInt32 = 0xE6E9F0
    var codeSize: CGFloat?

    static let body = Self(size: 15, lineHeight: 27, color: 0x222329, darkColor: 0xE6E9F0)
    static let list = body
    static let quote = Self(size: 15, lineHeight: 27, color: 0x646975, darkColor: 0x9CA2B0)
    static let code = Self(size: 12, lineHeight: 22.2, monospaced: true, color: 0x424654, darkColor: 0xD0D6E2)
    static let callout = Self(size: 13, lineHeight: 23.4, color: 0x535D6C, darkColor: 0xB8C1D1)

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
            tracking: tracking,
            color: level == 6 ? 0x646770 : 0x202127,
            darkColor: level == 6 ? 0x9CA2B0 : 0xF3F5FA)
    }

    static func table(heading: Bool) -> Self {
        Self(
            size: 12, lineHeight: 19.8, weight: heading ? .semibold : .regular,
            color: heading ? 0x626672 : 0x222329,
            darkColor: heading ? 0xA0A7B5 : 0xE6E9F0,
            codeSize: 11)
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

    func attributed(
        _ content: [MarkdownInline], alignment: NSTextAlignment = .left, dark: Bool = false
    ) -> NSAttributedString {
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
            let inkHex: UInt32
            if code {
                inkHex = dark ? 0xCFD6E4 : 0x515466
            } else {
                inkHex = dark ? darkColor : color
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: runFont,
                .foregroundColor: MarkdownPreviewPalette.native(inkHex),
                .kern: code ? 0 : tracking,
                .baselineOffset: baselineOffset,
            ]
            if styles.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.strikethroughColor] = MarkdownPreviewPalette.native(dark ? 0x676D7A : 0xADB0B8)
                attributes[.foregroundColor] = MarkdownPreviewPalette.native(dark ? 0x7E8492 : 0x858791)
            }
            if let url = inline.destination {
                attributes[.link] = url
                attributes[.foregroundColor] = MarkdownPreviewPalette.native(dark ? 0xFF8347 : 0xB94309)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = MarkdownPreviewPalette.native(dark ? 0x7D4226 : 0xE9B69D)
            } else if let rel = inline.relativeTarget {
                attributes[.link] = rel
                attributes[.foregroundColor] = MarkdownPreviewPalette.native(dark ? 0xFF8347 : 0xB94309)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = MarkdownPreviewPalette.native(dark ? 0x7D4226 : 0xE9B69D)
            }
            let run = NSAttributedString(string: inline.text, attributes: attributes)
            result.append(
                code
                    ? InlineCodeDecoration.decorate(
                        run, fontSize: pointSize,
                        fill: MarkdownPreviewPalette.native(dark ? 0x222630 : 0xF3F3F6),
                        border: MarkdownPreviewPalette.native(dark ? 0x303543 : 0xEAEAF0)) : run)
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

private enum MarkdownRelativeLinkActionKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    var markdownOpenRelativeLink: (@MainActor (String) -> Void)? {
        get { self[MarkdownRelativeLinkActionKey.self] }
        set { self[MarkdownRelativeLinkActionKey.self] = newValue }
    }
}

struct MarkdownInlineText: View {
    let content: [MarkdownInline]
    var typography = MarkdownPreviewTypography.body
    var alignment: NSTextAlignment = .left
    @Environment(\.openURL) private var openURL
    @Environment(\.markdownOpenRelativeLink) private var openRelativeLink
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let baseline = firstBaseline
        ReadOnlyRichText(
            text: typography.attributed(content, alignment: alignment, dark: colorScheme == .dark),
            openLink: { openURL($0) },
            openRelativeLink: { openRelativeLink?($0) }
        )
        .fixedSize(horizontal: false, vertical: true)
        .alignmentGuide(.firstTextBaseline) { _ in baseline }
    }

    private var firstBaseline: CGFloat {
        let font = typography.font
        return (typography.lineHeight - font.ascender + font.descender) / 2 + font.ascender
    }
}
