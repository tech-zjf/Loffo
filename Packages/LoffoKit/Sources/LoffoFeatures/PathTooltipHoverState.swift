import Foundation

struct PathTooltipHoverState: Equatable {
    private(set) var isHovering = false
    private(set) var isPresented = false

    mutating func hoverChanged(_ value: Bool) {
        isHovering = value
        if !value { isPresented = false }
    }

    mutating func revealAfterDelay() {
        guard isHovering else { return }
        isPresented = true
    }

    mutating func reset() {
        isHovering = false
        isPresented = false
    }
}
