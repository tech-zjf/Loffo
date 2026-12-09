import CoreGraphics

@main
struct PresentedLatencyStateTests {
    static func main() {
        convertsMachTicksToNanosecondsWithoutMixingUnits()
        correlatesCommandDownToFirstCompleteTargetFrame()
        rejectsAnAlreadyVisibleTarget()
        rejectsDroppedAndUnrecognizedFrameIntervals()
        rejectsOverlappingInputsAndUnmatchedInput()
        rejectsAmbiguousWindowFrames()
        rejectsCoveredWindowFrames()
        validatesDisplayRefreshCadence()
        excludesAutomatedNavigationEventsFromMeasurements()
        print("presented latency state: 10 cases passed")
    }

    static func excludesAutomatedNavigationEventsFromMeasurements() {
        let marker = PresentedLatencyInput.automatedEventSourceUserData
        expect(
            PresentedLatencyInput.isMeasuredTrigger(
                keyCode: 125, flags: .maskCommand, sourceUserData: 0))
        expect(
            !PresentedLatencyInput.isMeasuredTrigger(
                keyCode: 125, flags: .maskCommand, sourceUserData: marker))
        expect(
            !PresentedLatencyInput.isMeasuredTrigger(
                keyCode: 126, flags: .maskCommand, sourceUserData: 0))
        expect(
            !PresentedLatencyInput.isMeasuredTrigger(
                keyCode: 125, flags: [], sourceUserData: 0))

        guard let automated = CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: true),
            let user = CGEvent(keyboardEventSource: nil, virtualKey: 125, keyDown: true)
        else {
            fatalError("Unable to construct trigger events for marker regression")
        }
        automated.flags = .maskCommand
        automated.setIntegerValueField(.eventSourceUserData, value: marker)
        user.flags = .maskCommand
        expect(!PresentedLatencyInput.isMeasuredTrigger(automated, keyCode: 125))
        expect(PresentedLatencyInput.isMeasuredTrigger(user, keyCode: 125))
    }

    static func validatesDisplayRefreshCadence() {
        expect(PresentedLatencyCadence(refreshRate: 60)?.frameIntervalNanoseconds == 16_666_667)
        expect(PresentedLatencyCadence(refreshRate: 120)?.frameIntervalNanoseconds == 8_333_333)
        expect(PresentedLatencyCadence(refreshRate: 0) == nil)
        expect(PresentedLatencyCadence(refreshRate: .infinity) == nil)
        expect(PresentedLatencyCadence(refreshRate: 1_001) == nil)
    }

    static func rejectsAmbiguousWindowFrames() {
        let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
        let target = PresentedWindowFrame(windowID: 42, frame: frame)
        expect(PresentedLatencyWindowIdentity.uniquelyMatches(windowID: 42, frame: frame, among: [target]))
        expect(
            !PresentedLatencyWindowIdentity.uniquelyMatches(
                windowID: 42, frame: frame,
                among: [target, PresentedWindowFrame(windowID: 43, frame: frame)]))
        expect(
            !PresentedLatencyWindowIdentity.uniquelyMatches(
                windowID: 99, frame: frame, among: [target]))
        expect(
            !PresentedLatencyWindowIdentity.uniquelyMatches(
                windowID: 42, frame: CGRect(x: 11, y: 20, width: 800, height: 600), among: [target]))
    }

    static func rejectsCoveredWindowFrames() {
        let target = CGRect(x: 10, y: 20, width: 800, height: 600)
        let overlay = PresentedLatencySurface(
            windowID: 99, frame: CGRect(x: 10, y: 20, width: 300, height: 200), alpha: 1)
        expect(
            PresentedLatencyVisibility.firstObstruction(
                targetFrame: target, windowsAboveTarget: [overlay]) == 99)
        expect(
            PresentedLatencyVisibility.firstObstruction(
                targetFrame: target, windowsAboveTarget: [overlay], permittedSurfaceIDs: [99]) == nil)
        expect(
            PresentedLatencyVisibility.firstObstruction(
                targetFrame: target,
                windowsAboveTarget: [
                    PresentedLatencySurface(
                        windowID: 100, frame: CGRect(x: 900, y: 900, width: 10, height: 10), alpha: 1)
                ]) == nil)
        expect(
            PresentedLatencyVisibility.firstObstruction(
                targetFrame: target,
                windowsAboveTarget: [
                    PresentedLatencySurface(
                        windowID: 101, frame: CGRect(x: 10, y: 20, width: 300, height: 200), alpha: 0)
                ]) == nil)
        expect(
            PresentedLatencyVisibility.firstObstruction(
                targetFrame: target,
                windowsAboveTarget: [
                    PresentedLatencySurface(
                        windowID: 102,
                        frame: CGRect(x: CGFloat.nan, y: 20, width: 300, height: 200), alpha: 1)
                ]) == 102)
        expect(
            PresentedLatencyVisibility.firstObstruction(
                targetFrame: target,
                windowsAboveTarget: [
                    PresentedLatencySurface(
                        windowID: 103, frame: CGRect(x: 10, y: 20, width: 300, height: 200), alpha: Double.nan
                    )
                ])
                == 103)
    }

    static func convertsMachTicksToNanosecondsWithoutMixingUnits() {
        let clock = PresentedLatencyClock(numerator: 125, denominator: 3)
        expect(clock?.nanoseconds(forMachTicks: 3) == 125)
        expect(clock?.nanoseconds(forMachTicks: 4) == 166)
        expect(PresentedLatencyClock(numerator: 0, denominator: 1) == nil)
        expect(PresentedLatencyClock(numerator: 1, denominator: 0) == nil)
        let identity = PresentedLatencyClock(numerator: 1, denominator: 1)
        expect(identity?.nanoseconds(forMachTicks: UInt64.max) == UInt64.max)
        let overflow = PresentedLatencyClock(numerator: UInt32.max, denominator: 1)
        expect(overflow?.nanoseconds(forMachTicks: UInt64.max) == nil)
    }

    static func correlatesCommandDownToFirstCompleteTargetFrame() {
        let state = CaptureState(frameIntervalNanoseconds: 16_666_667)
        expect(
            state.recordFrame(
                time: 100_000_000, atStart: false, atEnd: false,
                recognitionNanoseconds: 1, failed: false) == .scrollToDocumentStart)
        expect(
            state.recordFrame(
                time: 116_000_000, atStart: true, atEnd: false,
                recognitionNanoseconds: 1, failed: false) == .scrollToDocumentEnd)
        state.recordKey(at: 120_000_000)
        expect(
            state.recordFrame(
                time: 136_000_000, atStart: false, atEnd: true,
                recognitionNanoseconds: 1, failed: false) == .scrollToDocumentStart)
        let result = state.finish().observations
        expect(result.count == 1 && result[0].valid)
        expect(result[0].latencyMilliseconds == 16)
        expect(result[0].presentedTimeNanoseconds == 136_000_000)
    }

    static func rejectsAnAlreadyVisibleTarget() {
        let state = CaptureState(frameIntervalNanoseconds: 16_666_667)
        _ = state.recordFrame(
            time: 100, atStart: false, atEnd: true,
            recognitionNanoseconds: 1, failed: false)
        state.recordKey(at: 110)
        _ = state.recordFrame(
            time: 120, atStart: false, atEnd: true,
            recognitionNanoseconds: 1, failed: false)
        let result = state.finish().observations
        expect(result.count == 1 && result[0].reason == "target-already-visible")
    }

    static func rejectsDroppedAndUnrecognizedFrameIntervals() {
        let dropped = readyState()
        dropped.recordKey(at: 120_000_000)
        _ = dropped.recordFrame(
            time: 150_000_000, atStart: false, atEnd: true,
            recognitionNanoseconds: 1, failed: false)
        expect(dropped.finish().observations.first?.reason == "frame-gap-in-measurement-window")

        let unrecognized = readyState()
        unrecognized.recordKey(at: 120_000_000)
        _ = unrecognized.recordFrame(
            time: 125_000_000, atStart: true, atEnd: false,
            recognitionNanoseconds: 2, failed: true)
        _ = unrecognized.recordFrame(
            time: 136_000_000, atStart: false, atEnd: true,
            recognitionNanoseconds: 1, failed: false)
        expect(unrecognized.finish().observations.first?.reason == "ocr-failure-in-measurement-window")
    }

    static func rejectsOverlappingInputsAndUnmatchedInput() {
        let overlap = readyState()
        overlap.recordKey(at: 120_000_000)
        overlap.recordKey(at: 121_000_000)
        _ = overlap.recordFrame(
            time: 130_000_000, atStart: false, atEnd: true,
            recognitionNanoseconds: 1, failed: false)
        let overlapResults = overlap.finish().observations
        expect(overlapResults.count == 2)
        expect(overlapResults.contains { $0.reason == "overlapping-trigger" })

        let unmatched = readyState()
        unmatched.recordKey(at: 120_000_000)
        _ = unmatched.recordFrame(
            time: 130_000_000, atStart: true, atEnd: false,
            recognitionNanoseconds: 1, failed: false)
        expect(unmatched.finish().observations.first?.reason == "no-matching-presented-frame")
    }

    static func readyState() -> CaptureState {
        let state = CaptureState(frameIntervalNanoseconds: 16_666_667)
        _ = state.recordFrame(
            time: 100_000_000, atStart: false, atEnd: false,
            recognitionNanoseconds: 1, failed: false)
        _ = state.recordFrame(
            time: 116_000_000, atStart: true, atEnd: false,
            recognitionNanoseconds: 1, failed: false)
        return state
    }

    static func expect(_ condition: @autoclosure () -> Bool, line: UInt = #line) {
        guard condition() else {
            fatalError("Presented latency state regression failed at test line \(line)")
        }
    }
}
