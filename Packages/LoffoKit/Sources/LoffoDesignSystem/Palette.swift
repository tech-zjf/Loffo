import SwiftUI

/// sRGB tokens measured against the approved workspace screens at 1280 × 720 points.
public enum LoffoPalette {
    public static let canvas = Color.white
    public static let navigationSurface = Color(red: 0.955, green: 0.955, blue: 0.960)
    public static let sidebarSurface = Color(red: 0.978, green: 0.978, blue: 0.982)
    public static let surface = Color.white
    public static let comparisonSurface = Color.white
    public static let accent = Color(red: 1.0, green: 0.38, blue: 0.06)
    public static let selection = ReadingRGB.selection.color
    public static let sidebarKeyboardFocus = Color(red: 0.93, green: 0.935, blue: 0.945)
    public static let text = Color(red: 0.08, green: 0.08, blue: 0.10)
    public static let secondary = Color(red: 0.42, green: 0.41, blue: 0.43)
    public static let border = Color(red: 0.91, green: 0.90, blue: 0.91)
    public static let added = Color(red: 0.0, green: 0.47, blue: 0.04)
    public static let modified = Color(red: 0.67, green: 0.45, blue: 0.18)
    public static let removed = Color(red: 0.85, green: 0.02, blue: 0.03)
    public static let addedBackground = ReadingRGB.added.color
    public static let removedBackground = ReadingRGB.removed.color
}

public enum LoffoMetrics {
    public static let rail: CGFloat = 64
    public static let sidebar: CGFloat = 284
    public static let header: CGFloat = 40
    // The window uses a transparent hidden titlebar and the workspace extends under it.
    // Keep the brand mark just below the native traffic-light controls.
    public static let railTopInset: CGFloat = 20
    public static let brandMark: CGFloat = 28
    public static let brandBottomSpacing: CGFloat = 10
    public static let toolbar: CGFloat = 42
    public static let statusBar: CGFloat = 32
    public static let reviewColumnHeader: CGFloat = 24
    public static let changesListInset: CGFloat = 8
    public static let changesRow: CGFloat = 32
    public static let row: CGFloat = 31
    public static let line: CGFloat = 20
    public static let codeSize: CGFloat = 12
    public static let radius: CGFloat = 18
    public static let comparisonRadius: CGFloat = 10
    public static let cardRadius: CGFloat = 12
}
