enum TabDirection { case previous, next }

extension WorkspaceModel {
    /// Commands belong to a scene. A shortcut may repeat before the next SwiftUI update, so
    /// resolve the current pane and its selection on each invocation, without retaining its tabs.
    var tabCycleAction: (@MainActor (TabDirection) -> Void)? {
        guard adjacentTabIndex(.next) != nil else { return nil }
        return { [weak self] direction in
            guard let self, let index = self.adjacentTabIndex(direction) else { return }
            let side = self.focusesSideEditor
            let group = side ? self.sideTabs : self.tabs
            if index == group.items.endIndex {
                self.placeGraph(toSide: side)
            } else {
                self.openEditor(group.items[index].id, toSide: side)
            }
        }
    }

    private func adjacentTabIndex(_ direction: TabDirection) -> Int? {
        let side = focusesSideEditor
        let group = side ? sideTabs : tabs
        let hasGraph = graphOnSide == side && historyTab != .closed
        let count = group.items.count + (hasGraph ? 1 : 0)
        guard count > 0 else { return nil }
        // The staging surface occupies the primary pane without selecting a document tab.
        // Enter the strip at either end instead of skipping the hidden document underneath.
        let selected =
            graphVisible(side: side)
            ? group.items.endIndex : !side && staging.active ? nil : group.activeIndex
        guard let selected else { return direction == .next ? 0 : count - 1 }
        guard count > 1 else { return nil }
        return (selected + (direction == .next ? 1 : count - 1)) % count
    }
}
