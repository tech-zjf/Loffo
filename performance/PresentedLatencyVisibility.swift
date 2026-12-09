import CoreGraphics

struct PresentedLatencySurface: Equatable {
    let windowID: UInt32
    let frame: CGRect
    let alpha: Double
}

enum PresentedLatencyVisibility {
    static func firstObstruction(
        targetFrame: CGRect, windowsAboveTarget: [PresentedLatencySurface],
        permittedSurfaceIDs: Set<UInt32> = []
    ) -> UInt32? {
        windowsAboveTarget.first { window in
            guard !permittedSurfaceIDs.contains(window.windowID) else { return false }
            if window.alpha.isFinite, window.alpha <= 0 { return false }
            let coordinates = [
                window.frame.minX, window.frame.minY, window.frame.width, window.frame.height,
            ]
            guard coordinates.allSatisfy(\.isFinite), min(window.frame.width, window.frame.height) > 0
            else { return true }
            return window.frame.intersects(targetFrame)
        }?.windowID
    }
}
