import SwiftUI

public enum LoffoTypography {
    public static let welcomeTitle = Font.system(size: 32, weight: .medium, design: .serif)
    public static let workspaceTitle = Font.system(size: 14, weight: .semibold, design: .rounded)
    public static let body = Font.system(size: 13)
    public static let control = Font.system(size: 12, weight: .medium)
    public static let section = Font.system(size: 11, weight: .semibold)
    public static let listRow = Font.system(size: 12)
    public static let listEmphasis = Font.system(size: 12, weight: .medium)
    public static let metadataSize: CGFloat = 11
    public static let metadata = Font.system(size: metadataSize)
}
