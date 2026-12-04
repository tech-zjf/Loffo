import Foundation

struct Observation: Codable {
    let inputTimeNanoseconds: UInt64
    let presentedTimeNanoseconds: UInt64?
    let latencyMilliseconds: Double?
    let valid: Bool
    let reason: String?
}

enum KeyAction: Equatable {
    case scrollToDocumentStart
    case scrollToDocumentEnd
}

final class CaptureState {
    private let lock = NSLock()
    private var keyTimes: [UInt64] = []
    private var nextKeyIndex = 0
    private var pending: UInt64?
    private var targetVisible = false
    private var lastFrameTime: UInt64?
    private var lastGapTime: UInt64?
    private var lastOCRFailureTime: UInt64?
    private let frameIntervalNanoseconds: UInt64
    private var initialResetSent = false
    private var waitingForStart = true
    private(set) var completeFrames: UInt64 = 0
    private(set) var ignoredFrames: UInt64 = 0
    private(set) var droppedFrameGaps: UInt64 = 0
    private(set) var ocrFailures: UInt64 = 0
    private(set) var observerNanoseconds: [UInt64] = []
    private(set) var observations: [Observation] = []

    init(frameIntervalNanoseconds: UInt64) {
        self.frameIntervalNanoseconds = frameIntervalNanoseconds
    }

    func recordKey(at timestamp: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard keyTimes.count < 5_000 else { return }
        keyTimes.append(timestamp)
    }

    func recordFrame(
        time: UInt64, atStart: Bool, atEnd: Bool, recognitionNanoseconds: UInt64,
        failed: Bool
    ) -> KeyAction? {
        lock.lock()
        defer { lock.unlock() }
        completeFrames += 1
        if failed {
            ocrFailures += 1
            lastOCRFailureTime = time
        }
        if observerNanoseconds.count < 20_000 { observerNanoseconds.append(recognitionNanoseconds) }

        if let previous = lastFrameTime, time > previous,
            time - previous > frameIntervalNanoseconds + frameIntervalNanoseconds / 2
        {
            droppedFrameGaps += 1
            lastGapTime = time
        }

        while nextKeyIndex < keyTimes.count, keyTimes[nextKeyIndex] <= time {
            let input = keyTimes[nextKeyIndex]
            nextKeyIndex += 1
            if targetVisible {
                observations.append(
                    Observation(
                        inputTimeNanoseconds: input, presentedTimeNanoseconds: nil,
                        latencyMilliseconds: nil, valid: false, reason: "target-already-visible"))
            } else if pending != nil {
                observations.append(
                    Observation(
                        inputTimeNanoseconds: input, presentedTimeNanoseconds: nil,
                        latencyMilliseconds: nil, valid: false, reason: "overlapping-trigger"))
            } else {
                pending = input
            }
        }
        if nextKeyIndex >= 64 {
            keyTimes.removeFirst(nextKeyIndex)
            nextKeyIndex = 0
        }

        if let input = pending, atEnd, time >= input {
            let frameGap = lastGapTime.map { $0 > input && $0 <= time } ?? false
            let recognitionGap = lastOCRFailureTime.map { $0 > input && $0 <= time } ?? false
            let latency = Double(time - input) / 1_000_000
            observations.append(
                Observation(
                    inputTimeNanoseconds: input,
                    presentedTimeNanoseconds: time,
                    latencyMilliseconds: latency,
                    valid: !frameGap && !recognitionGap,
                    reason: frameGap
                        ? "frame-gap-in-measurement-window"
                        : recognitionGap ? "ocr-failure-in-measurement-window" : nil))
            pending = nil
        }

        targetVisible = atEnd
        lastFrameTime = time
        if !failed, !initialResetSent {
            initialResetSent = true
            return .scrollToDocumentStart
        }
        if waitingForStart, atStart, !atEnd {
            waitingForStart = false
            return .scrollToDocumentEnd
        }
        if !waitingForStart, atEnd, pending == nil {
            waitingForStart = true
            return .scrollToDocumentStart
        }
        return nil
    }

    func recordIgnoredFrame() {
        lock.lock()
        ignoredFrames += 1
        lock.unlock()
    }

    func finish() -> (observations: [Observation], summary: [String: UInt64]) {
        lock.lock()
        defer { lock.unlock() }
        if let pending {
            observations.append(
                Observation(
                    inputTimeNanoseconds: pending, presentedTimeNanoseconds: nil,
                    latencyMilliseconds: nil, valid: false, reason: "no-matching-presented-frame"))
            self.pending = nil
        }
        let summary = [
            "completeFrames": completeFrames,
            "ignoredFrames": ignoredFrames,
            "droppedFrameGaps": droppedFrameGaps,
            "ocrFailures": ocrFailures,
            "observerSamples": UInt64(observerNanoseconds.count),
            "observerP95Nanoseconds": percentile(observerNanoseconds, 0.95),
        ]
        return (observations, summary)
    }
}

func percentile(_ values: [UInt64], _ percentile: Double) -> UInt64 {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * percentile).rounded(.up)))
    return sorted[index]
}
