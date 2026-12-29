import Testing

@testable import LoffoFeatures

@Test func pathTooltipWaitsForHoverDelayBeforePresenting() {
    var state = PathTooltipHoverState()

    state.hoverChanged(true)
    #expect(state.isHovering)
    #expect(!state.isPresented)

    state.revealAfterDelay()
    #expect(state.isPresented)
}

@Test func pathTooltipDoesNotPresentIfPointerLeavesBeforeDelay() {
    var state = PathTooltipHoverState()
    state.hoverChanged(true)
    state.hoverChanged(false)
    state.revealAfterDelay()

    #expect(!state.isHovering)
    #expect(!state.isPresented)
}

@Test func pathTooltipDismissesOnPointerExitAndReset() {
    var state = PathTooltipHoverState()
    state.hoverChanged(true)
    state.revealAfterDelay()
    #expect(state.isPresented)

    state.hoverChanged(false)
    #expect(!state.isPresented)

    state.hoverChanged(true)
    state.revealAfterDelay()
    state.reset()
    #expect(!state.isHovering)
    #expect(!state.isPresented)
}
