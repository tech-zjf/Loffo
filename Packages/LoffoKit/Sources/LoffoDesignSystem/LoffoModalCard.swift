import SwiftUI

/// Shared top-floating modal container unifying backdrop dismissal, `Esc` handling,
/// card geometry, border stroke, shadow, and top inset across command overlays.
public struct LoffoModalCard<Content: View>: View {
    private let width: CGFloat
    private let topPadding: CGFloat
    private let zIndex: Double
    private let onDismiss: () -> Void
    private let content: Content

    public init(
        width: CGFloat,
        topPadding: CGFloat = 14,
        zIndex: Double = 23,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.topPadding = topPadding
        self.zIndex = zIndex
        self.onDismiss = onDismiss
        self.content = content()
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .loffoCursor(.arrow)
                .onTapGesture(perform: onDismiss)

            content
                .frame(maxWidth: width)
                .background(LoffoPalette.elevatedSurface)
                .background(LoffoCursorShield())
                .loffoCursor(.arrow)
                .clipShape(RoundedRectangle(cornerRadius: LoffoMetrics.cardRadius, style: .circular))
                .overlay {
                    RoundedRectangle(cornerRadius: LoffoMetrics.cardRadius, style: .circular)
                        .strokeBorder(LoffoPalette.border.opacity(0.82), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
                .padding(.horizontal, 12)
                .padding(.top, topPadding)
                .onTapGesture {}
        }
        .zIndex(zIndex)
        .onExitCommand(perform: onDismiss)
    }
}
