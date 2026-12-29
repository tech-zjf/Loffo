import AppKit
import LoffoDesignSystem

@MainActor public enum EditorTypography {
    public struct Metrics: Equatable {
        public let fontSize: CGFloat
        public let lineHeight: CGFloat
        public let gutterFontSize: CGFloat
        public let code: NSFont
        public let comment: NSFont
        public let gutter: NSFont

        public var scale: CGFloat { fontSize / LoffoMetrics.codeSize }

        public func gutterWidth(isDiff: Bool, diffSide: Bool) -> CGFloat {
            let base: CGFloat = diffSide ? 70 : (isDiff ? 118 : 48)
            guard scale > 1.01 else { return base }
            return ceil(base * (1 + (scale - 1) * 0.65))
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            abs(lhs.fontSize - rhs.fontSize) < 0.01
        }
    }

    private static var cache: [Int: Metrics] = [:]

    public static let standard = metrics(forSize: LoffoMetrics.codeSize)

    // Menlo's 12 pt advance matches the approved source text (~7.22 pt per character).
    static var code: NSFont { standard.code }
    static var comment: NSFont { standard.comment }
    static var gutter: NSFont { standard.gutter }

    public static func metrics(forSize requested: CGFloat) -> Metrics {
        let clamped = min(
            max(requested, LoffoMetrics.minimumCodeSize), LoffoMetrics.maximumCodeSize)
        let bucket = Int((clamped * 2).rounded())
        if let cached = cache[bucket] { return cached }
        let size = CGFloat(bucket) / 2
        let gutterSize = max(9, (size * 11 / 12).rounded())
        let codeFont =
            NSFont(name: "Menlo-Regular", size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let commentFont = NSFont(name: "Menlo-Italic", size: size) ?? codeFont
        let gutterFont =
            NSFont(name: "Menlo-Regular", size: gutterSize)
            ?? NSFont.monospacedSystemFont(ofSize: gutterSize, weight: .regular)
        let resolved = Metrics(
            fontSize: size,
            lineHeight: LoffoMetrics.lineHeight(forCodeSize: size),
            gutterFontSize: gutterSize,
            code: codeFont,
            comment: commentFont,
            gutter: gutterFont)
        cache[bucket] = resolved
        return resolved
    }
}
