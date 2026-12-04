import LoffoDomain
import SwiftUI

enum MarkdownPreviewPalette {
    static let paper = Color(red: 0.996, green: 0.992, blue: 0.984)
    static let ink = Color(red: 0.16, green: 0.14, blue: 0.13)
    static let muted = Color(red: 0.36, green: 0.33, blue: 0.30)
    static let accent = Color(red: 0.57, green: 0.23, blue: 0.12)
    static let rule = Color(red: 0.88, green: 0.84, blue: 0.80)
    static let quoteFill = Color(red: 0.98, green: 0.96, blue: 0.93)
    static let quoteRail = Color(red: 0.77, green: 0.53, blue: 0.39)
    static let codeInk = Color(red: 0.38, green: 0.25, blue: 0.23)
    static let inlineCodeFill = Color(red: 0.95, green: 0.91, blue: 0.86)
    static let codeFill = Color(red: 0.964, green: 0.947, blue: 0.923)
    static let tableHeader = Color(red: 0.95, green: 0.92, blue: 0.88)
    static let tableStripe = Color(red: 0.987, green: 0.976, blue: 0.960)
}

enum MarkdownPreviewSpacing {
    static let pageHorizontal: CGFloat = 24
    static let pageTop: CGFloat = 24
    static let pageBottom: CGFloat = 32
    static let bodyLine: CGFloat = 3.5
    static let listLine: CGFloat = 2
    static let quoteLine: CGFloat = 4
    static let headingLine: CGFloat = 2
    static let codeLine: CGFloat = 2.5
    static let paragraph: CGFloat = 10
    static let headingAfterHeading: CGFloat = 9
    static let headingContent: CGFloat = 7
    static let headingBefore: CGFloat = 20
    static let compactHeadingBefore: CGFloat = 14
    static let listItem: CGFloat = 2
    static let listContinuation: CGFloat = 3
    static let structuredBlock: CGFloat = 12
    static let thematicBreak: CGFloat = 14
}

struct MarkdownPreviewTypography {
    let font: Font
    let inlineCode: Font
    let lineSpacing: CGFloat
    let tracking: CGFloat

    static let body = Self(
        font: .system(size: 15, design: .serif), inlineCode: .system(size: 13, design: .monospaced),
        lineSpacing: MarkdownPreviewSpacing.bodyLine, tracking: 0)
    static let list = Self(
        font: .system(size: 14, design: .serif), inlineCode: .system(size: 12.5, design: .monospaced),
        lineSpacing: MarkdownPreviewSpacing.listLine, tracking: 0)
    static let quote = Self(
        font: .system(size: 14, design: .serif), inlineCode: .system(size: 12.5, design: .monospaced),
        lineSpacing: MarkdownPreviewSpacing.quoteLine, tracking: 0)

    static func heading(level: Int) -> Self {
        let (size, tracking): (CGFloat, CGFloat) =
            switch level {
            case 1: (29, -0.42)
            case 2: (22, -0.18)
            case 3: (18, 0)
            case 4: (16, 0)
            case 5: (14, 0)
            default: (13, 0)
            }
        return Self(
            font: .system(size: size, weight: .semibold, design: level <= 2 ? .serif : .default),
            inlineCode: .system(size: size * 0.86, weight: .medium, design: .monospaced),
            lineSpacing: MarkdownPreviewSpacing.headingLine,
            tracking: tracking)
    }

    static func table(heading: Bool) -> Self {
        Self(
            font: .system(size: 13, weight: heading ? .semibold : .regular),
            inlineCode: .system(size: 11.5, design: .monospaced), lineSpacing: 2,
            tracking: heading ? 0.06 : 0)
    }
}

struct MarkdownInlineText: View {
    let content: [MarkdownInline]
    var typography = MarkdownPreviewTypography.body
    var ink = MarkdownPreviewPalette.ink

    var body: some View {
        Text(attributed)
            .foregroundStyle(ink)
            .lineSpacing(typography.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        for inline in content {
            let styles = inline.styles
            var run = AttributedString(inline.text)
            var font = styles.contains(.code) ? typography.inlineCode : typography.font
            if styles.contains(.strong) { font = font.bold() }
            if styles.contains(.emphasis) || styles.contains(.imageAlternative) { font = font.italic() }
            run.font = font
            if styles.contains(.code) {
                run.foregroundColor = MarkdownPreviewPalette.codeInk
                run.backgroundColor = MarkdownPreviewPalette.inlineCodeFill
            } else if typography.tracking != 0 {
                run.tracking = typography.tracking
            }
            if styles.contains(.strikethrough) {
                run.foregroundColor = MarkdownPreviewPalette.muted
                run.strikethroughStyle = .single
            }
            if styles.contains(.imageAlternative) || styles.contains(.link) {
                run.foregroundColor = MarkdownPreviewPalette.muted
            }
            if let url = inline.destination {
                run.link = url
                run.foregroundColor = MarkdownPreviewPalette.accent
                run.underlineStyle = .single
            }
            result.append(run)
        }
        return result
    }
}
