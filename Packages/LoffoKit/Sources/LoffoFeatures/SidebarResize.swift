import Foundation

enum SidebarResizeDirection: Equatable {
    case increase
    case decrease
}

enum SidebarResize {
    static let minimumWidth: CGFloat = 220
    static let collapseDragThreshold = PaneResize.collapseDragThreshold
    static let accessibilityStep: CGFloat = 16

    static func maximumWidth(for availableWidth: CGFloat) -> CGFloat {
        min(440, max(minimumWidth, availableWidth - 435))
    }

    static func resolve(startWidth: CGFloat, translation: CGFloat, maximumWidth: CGFloat)
        -> PaneResizeResolution
    {
        PaneResize.resolve(
            startWidth: startWidth, translation: translation,
            minimumWidth: minimumWidth, maximumWidth: maximumWidth)
    }

    static func adjust(
        startWidth: CGFloat, direction: SidebarResizeDirection, maximumWidth: CGFloat
    ) -> PaneResizeResolution {
        let translation = direction == .increase ? accessibilityStep : -accessibilityStep
        return resolve(startWidth: startWidth, translation: translation, maximumWidth: maximumWidth)
    }
}
