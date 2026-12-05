import CoreGraphics

enum PresentedLatencyInput {
    static let automatedEventSourceUserData: Int64 = 0x4C4F_4646_4F4C_4154

    static func isMeasuredTrigger(_ event: CGEvent, keyCode: Int64) -> Bool {
        isMeasuredTrigger(
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags,
            sourceUserData: event.getIntegerValueField(.eventSourceUserData))
            && event.getIntegerValueField(.keyboardEventKeycode) == keyCode
    }

    static func isMeasuredTrigger(keyCode: Int64, flags: CGEventFlags, sourceUserData: Int64) -> Bool {
        keyCode == 125 && flags.contains(.maskCommand)
            && sourceUserData != automatedEventSourceUserData
    }
}
