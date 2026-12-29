import AppKit
import SwiftUI

public enum AppearancePreference: String, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    public var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// Adaptive sRGB tokens. Light tokens match the approved workspace screens byte-for-byte;
/// dark tokens provide an obsidian neutral palette preserving Loffo's warm orange accent.
public enum LoffoPalette {
    private static func adaptive(
        light: (Double, Double, Double, Double), dark: (Double, Double, Double, Double)
    ) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let (r, g, b, a) = isDark ? dark : light
                return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
            })
    }

    public static let canvas = adaptive(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.082, 0.086, 0.102, 1.0))
    public static let navigationSurface = adaptive(
        light: (0.942, 0.945, 0.952, 1.0),
        dark: (0.067, 0.071, 0.086, 1.0))
    public static let sidebarSurface = adaptive(
        light: (0.976, 0.977, 0.982, 1.0),
        dark: (0.098, 0.102, 0.120, 1.0))
    public static let surface = adaptive(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.082, 0.086, 0.102, 1.0))
    public static let elevatedSurface = adaptive(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.125, 0.132, 0.156, 1.0))
    public static let comparisonSurface = adaptive(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (0.082, 0.086, 0.102, 1.0))
    public static let accent = adaptive(
        light: (0.95, 0.36, 0.06, 1.0),
        dark: (1.0, 0.44, 0.15, 1.0))
    public static let accentSubtle = adaptive(
        light: (0.95, 0.36, 0.06, 0.10),
        dark: (1.0, 0.44, 0.15, 0.15))
    public static let addedSubtle = adaptive(
        light: (0.0, 0.50, 0.16, 0.10),
        dark: (0.247, 0.725, 0.314, 0.14))
    public static let selection = ReadingRGB.dynamic(
        light: ReadingRGB.selection, dark: ReadingRGB.darkSelection)
    public static let neutralSelection = adaptive(
        light: (0.918, 0.924, 0.938, 1.0),
        dark: (0.168, 0.180, 0.216, 1.0))
    public static let hoverSurface = adaptive(
        light: (0.0, 0.0, 0.0, 0.045),
        dark: (1.0, 1.0, 1.0, 0.06))
    public static let sidebarKeyboardFocus = adaptive(
        light: (0.932, 0.936, 0.948, 1.0),
        dark: (0.142, 0.152, 0.184, 1.0))
    public static let toolbarControlFill = adaptive(
        light: (0.0, 0.0, 0.0, 0.035),
        dark: (1.0, 1.0, 1.0, 0.065))
    public static let text = adaptive(
        light: (0.09, 0.095, 0.115, 1.0),
        dark: (0.925, 0.933, 0.949, 1.0))
    public static let secondary = adaptive(
        light: (0.43, 0.44, 0.48, 1.0),
        dark: (0.565, 0.584, 0.635, 1.0))
    public static let border = adaptive(
        light: (0.885, 0.890, 0.905, 1.0),
        dark: (0.180, 0.192, 0.226, 1.0))
    public static let added = adaptive(
        light: (0.0, 0.47, 0.04, 1.0),
        dark: (0.247, 0.725, 0.314, 1.0))
    public static let modified = adaptive(
        light: (0.67, 0.45, 0.18, 1.0),
        dark: (0.851, 0.608, 0.306, 1.0))
    public static let warning = adaptive(
        light: (0.84, 0.44, 0.04, 1.0),
        dark: (0.98, 0.62, 0.22, 1.0))
    public static let removed = adaptive(
        light: (0.85, 0.02, 0.03, 1.0),
        dark: (0.973, 0.318, 0.286, 1.0))
    public static let addedBackground = ReadingRGB.dynamic(
        light: ReadingRGB.added, dark: ReadingRGB.darkAdded)
    public static let removedBackground = ReadingRGB.dynamic(
        light: ReadingRGB.removed, dark: ReadingRGB.darkRemoved)
    public static let addedWordBackground = ReadingRGB.dynamic(
        light: ReadingRGB.addedWord, dark: ReadingRGB.darkAddedWord)
    public static let removedWordBackground = ReadingRGB.dynamic(
        light: ReadingRGB.removedWord, dark: ReadingRGB.darkRemovedWord)
    public static let findMatchBackground = adaptive(
        light: (0.988, 0.898, 0.651, 0.72),
        dark: (0.420, 0.310, 0.086, 0.78))
    public static let findActiveMatchBackground = adaptive(
        light: (1.0, 0.620, 0.240, 0.85),
        dark: (0.769, 0.365, 0.086, 0.92))
}

public enum LoffoMetrics {
    public static let rail: CGFloat = 64
    public static let sidebar: CGFloat = 256
    public static let header: CGFloat = 40
    // The window uses a transparent hidden titlebar and the workspace extends under it.
    // Keep the brand mark just below the native traffic-light controls.
    public static let railTopInset: CGFloat = 20
    public static let brandMark: CGFloat = 28
    public static let brandBottomSpacing: CGFloat = 10
    public static let toolbar: CGFloat = 40
    public static let statusBar: CGFloat = 28
    /// Shared sub-header height unifying Files, Changes, Search headers and the Editor Tab Strip.
    public static let reviewColumnHeader: CGFloat = 34
    public static let tabStrip: CGFloat = 34
    public static let changesListInset: CGFloat = 8
    public static let changesRow: CGFloat = 32
    public static let row: CGFloat = 30
    public static let line: CGFloat = 20
    public static let codeSize: CGFloat = 12
    public static let minimumCodeSize: CGFloat = 9
    public static let maximumCodeSize: CGFloat = 28
    public static let radius: CGFloat = 8
    public static let comparisonRadius: CGFloat = 8
    public static let cardRadius: CGFloat = 10

    public static func lineHeight(forCodeSize size: CGFloat) -> CGFloat {
        let clamped = min(max(size, minimumCodeSize), maximumCodeSize)
        if abs(clamped - codeSize) < 0.01 { return line }
        return ceil(clamped * line / codeSize)
    }
}
