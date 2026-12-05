import CoreGraphics

enum PresentedLatencyInput {
    static let automatedEventSourceUserData: Int64 = 0x4C4F_4646_4F4C_4154

    static func isMeasuredTrigger(keyCode: Int64, flags: CGEventFlags, sourceUserData: Int64) -> Bool {
        keyCode == 125 && flags.contains(.maskCommand)
            && sourceUserData != automatedEventSourceUserData
    }
}
