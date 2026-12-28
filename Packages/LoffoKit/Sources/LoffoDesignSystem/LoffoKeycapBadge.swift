import SwiftUI

/// Compact native macOS keyboard-shortcut keycap pill for empty states and onboarding hints.
public struct LoffoKeycapBadge: View {
    private let keys: String

    public init(_ keys: String) {
        self.keys = keys
    }

    public var body: some View {
        Text(verbatim: keys)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(LoffoPalette.secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                LoffoPalette.toolbarControlFill,
                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.6)
            }
    }
}
