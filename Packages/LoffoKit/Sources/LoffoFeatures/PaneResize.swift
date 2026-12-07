import SwiftUI

struct PaneResizeResolution: Equatable {
    let width: CGFloat
    let isCollapsed: Bool
}

/// Both the file sidebar and Markdown preview stop at their minimum before an additional
/// 20 pt of pointer travel closes the pane. Window resizing alone never triggers collapse.
enum PaneResize {
    static let collapseDragThreshold: CGFloat = 20
    /// AppKit drag coordinates can land fractionally around the exact threshold after layout.
    static let collapseBoundaryTolerance: CGFloat = 0.001

    static func resolve(
        startWidth: CGFloat, translation: CGFloat, minimumWidth: CGFloat, maximumWidth: CGFloat
    ) -> PaneResizeResolution {
        let targetWidth = startWidth + translation
        let collapseBoundary = minimumWidth - collapseDragThreshold + collapseBoundaryTolerance
        guard targetWidth > collapseBoundary else {
            return PaneResizeResolution(width: 0, isCollapsed: true)
        }
        return PaneResizeResolution(
            width: min(max(minimumWidth, targetWidth), maximumWidth), isCollapsed: false)
    }

    static func visibilityTransaction(reduceMotion: Bool) -> Transaction {
        var transaction = Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.2))
        transaction.disablesAnimations = reduceMotion
        return transaction
    }
}
