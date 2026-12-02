import SwiftUI

extension EnvironmentValues {
    /// Distance from each end of a scroll track to the straight part of its containing panel.
    @Entry public var loffoScrollTrackInsets = EdgeInsets()
}

extension View {
    public func loffoScrollCornerClearance(_ radius: CGFloat, edges: Edge.Set = .all) -> some View {
        environment(
            \.loffoScrollTrackInsets,
            EdgeInsets(
                top: edges.contains(.top) ? radius : 0,
                leading: edges.contains(.leading) ? radius : 0,
                bottom: edges.contains(.bottom) ? radius : 0,
                trailing: edges.contains(.trailing) ? radius : 0))
    }
}
