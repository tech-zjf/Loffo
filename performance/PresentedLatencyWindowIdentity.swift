import CoreGraphics

struct PresentedWindowFrame: Equatable {
    let windowID: UInt32
    let frame: CGRect
}

enum PresentedLatencyWindowIdentity {
    static func uniquelyMatches(windowID: UInt32, frame: CGRect, among windows: [PresentedWindowFrame])
        -> Bool
    {
        let matchingID = windows.filter { $0.windowID == windowID }
        guard matchingID.count == 1, approximatelyEqual(matchingID[0].frame, frame) else { return false }
        return windows.filter { approximatelyEqual($0.frame, frame) }.count == 1
    }

    private static func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 1 && abs(lhs.minY - rhs.minY) < 1
            && abs(lhs.width - rhs.width) < 1 && abs(lhs.height - rhs.height) < 1
    }
}
