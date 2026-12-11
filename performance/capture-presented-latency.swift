// Capture input-to-presented-content latency for one already verified editor window.
// This probe records only selected key timestamps and OCR match results; it never writes frames or recognized text.
import AppKit
import ApplicationServices
import CoreMedia
import CryptoKit
import Darwin
import ScreenCaptureKit
import Vision

final class FrameOutput: NSObject, SCStreamOutput {
    let state: CaptureState
    let resetTarget: String
    let endTarget: String
    let ownerPID: pid_t
    let windowID: UInt32
    let windowFrame: CGRect
    let permittedSurfaceIDs: Set<UInt32>
    let machClock: PresentedLatencyClock

    init(
        state: CaptureState, resetTarget: String, endTarget: String, ownerPID: pid_t,
        windowID: UInt32, windowFrame: CGRect, permittedSurfaceIDs: Set<UInt32>,
        machClock: PresentedLatencyClock
    ) {
        self.state = state
        self.resetTarget = resetTarget
        self.endTarget = endTarget
        self.ownerPID = ownerPID
        self.windowID = windowID
        self.windowFrame = windowFrame
        self.permittedSurfaceIDs = permittedSurfaceIDs
        self.machClock = machClock
    }

    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType
    ) {
        guard type == .screen,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let attachment = attachments.first,
            let rawStatus = attachment[.status] as? Int,
            let status = SCFrameStatus(rawValue: rawStatus),
            status == .complete,
            let displayTimeTicks = attachment[.displayTime] as? UInt64,
            let displayTime = machClock.nanoseconds(forMachTicks: displayTimeTicks),
            let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else {
            state.recordIgnoredFrame()
            return
        }

        let started = DispatchTime.now().uptimeNanoseconds
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        var failed = false
        var atStart = false
        var atEnd = false
        do {
            try VNImageRequestHandler(cvPixelBuffer: pixelBuffer).perform([request])
            let recognized = (request.results ?? []).compactMap { result -> String? in
                guard let candidate = result.topCandidates(1).first else { return nil }
                return candidate.string
            }
            atStart = recognized.contains { $0.localizedCaseInsensitiveContains(resetTarget) }
            atEnd = recognized.contains { $0.localizedCaseInsensitiveContains(endTarget) }
        } catch {
            failed = true
        }
        if let action = state.recordFrame(
            time: displayTime, atStart: atStart, atEnd: atEnd,
            recognitionNanoseconds: DispatchTime.now().uptimeNanoseconds - started,
            failed: failed)
        {
            let targetPID = ownerPID
            let targetWindowID = windowID
            let targetFrame = windowFrame
            let permittedSurfaceIDs = self.permittedSurfaceIDs
            DispatchQueue.main.async {
                guard
                    focusedWindowMatches(pid: targetPID, windowID: targetWindowID, frame: targetFrame)
                        && targetWindowIsUnobstructed(
                            windowID: targetWindowID, frame: targetFrame,
                            permittedSurfaceIDs: permittedSurfaceIDs)
                else {
                    return
                }
                postCommandKey(action == .scrollToDocumentEnd ? 125 : 126)
            }
        }
    }
}

func focusedWindowMatches(pid: pid_t, windowID: UInt32, frame expectedFrame: CGRect) -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
    guard targetWindowFrameIsUnique(pid: pid, windowID: windowID, expectedFrame: expectedFrame) else {
        return false
    }
    let application = AXUIElementCreateApplication(pid)
    var focusedValue: CFTypeRef?
    guard
        AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &focusedValue)
            == .success,
        let focusedValue,
        CFGetTypeID(focusedValue) == AXUIElementGetTypeID()
    else { return false }
    let focusedWindow = unsafeDowncast(focusedValue, to: AXUIElement.self)
    func value(_ attribute: String) -> AXValue? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedWindow, attribute as CFString, &result) == .success,
            let result,
            CFGetTypeID(result) == AXValueGetTypeID()
        else { return nil }
        return unsafeDowncast(result, to: AXValue.self)
    }
    guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute) else { return false }
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &dimensions) else {
        return false
    }
    let actualFrame = CGRect(origin: origin, size: dimensions)
    return abs(actualFrame.minX - expectedFrame.minX) < 1
        && abs(actualFrame.minY - expectedFrame.minY) < 1
        && abs(actualFrame.width - expectedFrame.width) < 1
        && abs(actualFrame.height - expectedFrame.height) < 1
}

func targetWindowFrameIsUnique(pid: pid_t, windowID: UInt32, expectedFrame: CGRect) -> Bool {
    guard
        let entries = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]
    else { return false }
    let windows = entries.compactMap { entry -> PresentedWindowFrame? in
        guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
            let id = entry[kCGWindowNumber as String] as? UInt32,
            let rawBounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
            let frame = CGRect(dictionaryRepresentation: rawBounds as CFDictionary)
        else { return nil }
        return PresentedWindowFrame(windowID: id, frame: frame)
    }
    return PresentedLatencyWindowIdentity.uniquelyMatches(
        windowID: windowID, frame: expectedFrame, among: windows)
}

func titlebarSurfaceIDs(pid: pid_t, documentFrame: CGRect) -> Set<UInt32> {
    guard
        let entries = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]],
        AXIsProcessTrusted()
    else { return [] }
    let owned = entries.compactMap { entry -> (id: UInt32, frame: CGRect)? in
        guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
            (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
            let id = entry[kCGWindowNumber as String] as? UInt32,
            let rawBounds = entry[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: rawBounds)
        else { return nil }
        return (id, frame)
    }
    guard owned.count >= 2 else { return [] }
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute),
            CFGetTypeID(position) == AXValueGetTypeID(),
            let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &origin),
            AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &dimensions)
        else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }
    let application = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(application, 0.2)
    guard let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement],
        let document = windows.first(where: { frame($0)?.equalTo(documentFrame) == true })
    else { return [] }
    let buttons = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute].compactMap {
        name -> CGRect? in
        guard let value = attribute(document, name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return frame(unsafeDowncast(value, to: AXUIElement.self))
    }
    guard buttons.count == 3 else { return [] }
    let left = buttons.map(\.minX).min()
    let top = buttons.map(\.minY).min()
    let right = buttons.map(\.maxX).max()
    let bottom = buttons.map(\.maxY).max()
    guard let left, let top, let right, let bottom else { return [] }
    let cluster = CGRect(x: left, y: top, width: right - left, height: bottom - top)
    return Set(
        owned.compactMap { surface in
            guard surface.frame != documentFrame, documentFrame.contains(surface.frame),
                surface.frame.contains(cluster),
                cluster.insetBy(dx: -5, dy: -5).contains(surface.frame)
            else { return nil }
            return surface.id
        })
}

func targetWindowIsUnobstructed(
    windowID: UInt32, frame targetFrame: CGRect, permittedSurfaceIDs: Set<UInt32>
) -> Bool {
    guard
        let entries = CGWindowListCopyWindowInfo(
            [.optionOnScreenAboveWindow, .excludeDesktopElements], windowID)
            as? [[String: Any]]
    else { return false }
    let windows = entries.compactMap { entry -> PresentedLatencySurface? in
        guard let id = entry[kCGWindowNumber as String] as? UInt32,
            let rawBounds = entry[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: rawBounds)
        else { return nil }
        let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
        return PresentedLatencySurface(windowID: id, frame: bounds, alpha: alpha)
    }
    // Fail closed if a WindowServer entry can't be parsed. Invisible windows don't occlude content.
    guard windows.count == entries.count else { return false }
    var permitted = permittedSurfaceIDs
    while let obstruction = PresentedLatencyVisibility.firstObstruction(
        targetFrame: targetFrame, windowsAboveTarget: windows, permittedSurfaceIDs: permitted)
    {
        guard
            let blocked = entries.first(where: {
                ($0[kCGWindowNumber as String] as? UInt32) == obstruction
            })
        else { return false }
        guard isSafeDockBackdrop(blocked, targetFrame: targetFrame) else { return false }
        permitted.insert(obstruction)
    }
    return true
}

func isSafeDockBackdrop(_ entry: [String: Any], targetFrame: CGRect) -> Bool {
    guard
        let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .first?.processIdentifier,
        (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == dockPID,
        (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 20,
        let rawBounds = entry[kCGWindowBounds as String] as? NSDictionary,
        let backdrop = CGRect(dictionaryRepresentation: rawBounds)
    else { return false }
    return NSScreen.screens.contains { screen in
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        else { return false }
        let frame = CGDisplayBounds(displayID)
        let cocoaFrame = screen.frame
        let visible = CGRect(
            x: frame.minX + screen.visibleFrame.minX - cocoaFrame.minX,
            y: frame.minY + cocoaFrame.maxY - screen.visibleFrame.maxY,
            width: screen.visibleFrame.width,
            height: screen.visibleFrame.height)
        return approximatelyEqual(frame, backdrop) && !approximatelyEqual(frame, visible)
            && visible.contains(targetFrame)
    }
}

func approximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
    abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1
        && abs(lhs.width - rhs.width) <= 1 && abs(lhs.height - rhs.height) <= 1
}

func postCommandKey(_ keyCode: UInt16) {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
    else { return }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.setIntegerValueField(.eventSourceUserData, value: PresentedLatencyInput.automatedEventSourceUserData)
    up.setIntegerValueField(.eventSourceUserData, value: PresentedLatencyInput.automatedEventSourceUserData)
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
}

struct Arguments {
    let windowID: CGWindowID
    let resetTarget: String
    let target: String
    let seconds: Double
    let output: URL

    init(_ values: [String]) throws {
        guard values.count == 9, values[0] == "--window-id", values[2] == "--reset-text",
            values[4] == "--target-text", values[6] == "--seconds",
            let window = UInt32(values[1]), window > 0,
            !values[3].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !values[5].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let seconds = Double(values[7]), seconds >= 1, seconds <= 3600
        else {
            throw NSError(
                domain: "PresentedLatency", code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Usage: capture-presented-latency --window-id ID --reset-text TOP_LINE --target-text BOTTOM_LINE --seconds N <output.json>"
                ])
        }
        windowID = window
        resetTarget = values[3]
        target = values[5]
        self.seconds = seconds
        output = URL(fileURLWithPath: values[8])
    }
}

final class EventContext {
    private let lock = NSLock()
    private var state: CaptureState?
    private var keyCode: Int64 = -1

    func install(state: CaptureState, keyCode: Int64) {
        lock.lock()
        self.state = state
        self.keyCode = keyCode
        lock.unlock()
    }

    func record(event: CGEvent) {
        lock.lock()
        let measuredTrigger = PresentedLatencyInput.isMeasuredTrigger(
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags,
            sourceUserData: event.getIntegerValueField(.eventSourceUserData))
        let destination = measuredTrigger && keyCode == 125 ? state : nil
        lock.unlock()
        destination?.recordKey(at: event.timestamp)
    }
}

private func keyTapCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .keyDown, let userInfo {
        Unmanaged<EventContext>.fromOpaque(userInfo).takeUnretainedValue().record(event: event)
    }
    return Unmanaged.passUnretained(event)
}

func runEventTapLoop(
    for seconds: Double, ownerPID: pid_t, windowID: UInt32, windowFrame: CGRect,
    permittedSurfaceIDs: Set<UInt32>
) throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ownerPID else {
            throw NSError(
                domain: "PresentedLatency", code: 7,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Target application lost keyboard focus during capture; discard this run"
                ])
        }
        guard targetWindowFrameIsUnique(pid: ownerPID, windowID: windowID, expectedFrame: windowFrame),
            targetWindowIsUnobstructed(
                windowID: windowID, frame: windowFrame, permittedSurfaceIDs: permittedSurfaceIDs)
        else {
            throw NSError(
                domain: "PresentedLatency", code: 10,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Target window became covered or changed identity during capture; discard this run"
                ])
        }
        _ = CFRunLoopRunInMode(.defaultMode, 0.05, true)
    }
}

@main
struct PresentedLatencyCapture {
    static func main() async {
        do {
            try await run()
        } catch {
            fputs("capture-presented-latency: \(error.localizedDescription)\n", stderr)
            exit(2)
        }
    }

    static func run() async throws {
        let arguments = try Arguments(Array(CommandLine.arguments.dropFirst()))
        guard CGPreflightScreenCaptureAccess(), AXIsProcessTrusted() else {
            throw NSError(
                domain: "PresentedLatency", code: 6,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Grant Screen Recording and Accessibility permissions, then restart this tool"
                ])
        }
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true
        )
        guard
            let window = content.windows.first(where: { $0.windowID == arguments.windowID }),
            let ownerPID = window.owningApplication?.processID,
            focusedWindowMatches(pid: ownerPID, windowID: window.windowID, frame: window.frame)
        else {
            throw NSError(
                domain: "PresentedLatency", code: 4,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Target window must exist, be on screen and belong to the frontmost application"
                ])
        }

        let permittedSurfaceIDs = titlebarSurfaceIDs(pid: ownerPID, documentFrame: window.frame)
        guard
            targetWindowIsUnobstructed(
                windowID: window.windowID, frame: window.frame, permittedSurfaceIDs: permittedSurfaceIDs)
        else {
            throw NSError(
                domain: "PresentedLatency", code: 10,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Target window is covered by another on-screen window; move it into view and retry"
                ])
        }

        let containingDisplays = content.displays.filter {
            $0.frame.insetBy(dx: -1, dy: -1).contains(window.frame)
        }
        guard containingDisplays.count == 1,
            let displayMode = CGDisplayCopyDisplayMode(containingDisplays[0].displayID),
            let cadence = PresentedLatencyCadence(refreshRate: displayMode.refreshRate)
        else {
            throw NSError(
                domain: "PresentedLatency", code: 9,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Cannot determine one containing display and its current refresh rate for the target window"
                ])
        }

        guard let machClock = PresentedLatencyClock() else {
            throw NSError(
                domain: "PresentedLatency", code: 8,
                userInfo: [NSLocalizedDescriptionKey: "Cannot read the system Mach timebase"])
        }
        let state = CaptureState(frameIntervalNanoseconds: cadence.frameIntervalNanoseconds)
        let eventContext = EventContext()
        eventContext.install(state: state, keyCode: 125)
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: mask, callback: keyTapCallback,
                userInfo: Unmanaged.passUnretained(eventContext).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        else {
            throw NSError(
                domain: "PresentedLatency", code: 5,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Cannot create the selected-key event tap; check macOS Input Monitoring permission"
                ])
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(window.frame.width.rounded()))
        configuration.height = max(1, Int(window.frame.height.rounded()))
        configuration.minimumFrameInterval = .zero
        configuration.queueDepth = 3
        configuration.capturesAudio = false
        configuration.showsCursor = false
        let stream = SCStream(
            filter: SCContentFilter(desktopIndependentWindow: window),
            configuration: configuration, delegate: nil)
        let output = FrameOutput(
            state: state, resetTarget: arguments.resetTarget, endTarget: arguments.target,
            ownerPID: ownerPID, windowID: window.windowID, windowFrame: window.frame,
            permittedSurfaceIDs: permittedSurfaceIDs, machClock: machClock)
        try stream.addStreamOutput(
            output, type: .screen,
            sampleHandlerQueue: DispatchQueue(label: "loffo.presented-latency.frames"))
        try await stream.startCapture()
        let captureStartedAt = DispatchTime.now().uptimeNanoseconds
        fputs(
            "Capturing window \(arguments.windowID); automated Command+Up/Down cycles will start when the top line is visible. No keystroke text or image data is saved.\n",
            stderr)
        try runEventTapLoop(
            for: arguments.seconds, ownerPID: ownerPID, windowID: window.windowID,
            windowFrame: window.frame, permittedSurfaceIDs: permittedSurfaceIDs)
        let captureEndedAt = DispatchTime.now().uptimeNanoseconds
        try await stream.stopCapture()
        let captureDuration = captureEndedAt - captureStartedAt
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)

        let finished = state.finish()
        let valid = finished.observations.filter(\.valid).compactMap(\.latencyMilliseconds)
        let report: [String: Any] = [
            "schemaVersion": 1,
            "method":
                "Mach-tick-converted ScreenCaptureKit displayTime plus nanosecond CGEvent timestamp and per-complete-frame Vision OCR",
            "clockConversion": [
                "machTimebaseNumerator": machClock.numerator,
                "machTimebaseDenominator": machClock.denominator,
                "displayTimeInputUnit": "mach-absolute-time-ticks",
                "eventTimestampUnit": "nanoseconds-since-startup",
                "normalizedUnit": "nanoseconds-since-startup",
            ],
            "windowID": arguments.windowID,
            "ownerPID": ownerPID,
            "windowDisplayID": containingDisplays[0].displayID,
            "displayRefreshRateFPS": cadence.framesPerSecond,
            "inputSequence": ["Command+Up to reset", "Command+Down to measure"],
            "resetTextSHA256": SHA256.hash(data: Data(arguments.resetTarget.utf8))
                .map { String(format: "%02x", $0) }.joined(),
            "targetTextSHA256": SHA256.hash(data: Data(arguments.target.utf8))
                .map { String(format: "%02x", $0) }.joined(),
            "durationSeconds": arguments.seconds,
            "captureFPS": captureDuration > 0
                ? Double(finished.summary["completeFrames"] ?? 0) * 1_000_000_000
                    / Double(captureDuration)
                : 0,
            "frameSummary": finished.summary,
            "validObservationCount": valid.count,
            "invalidObservationCount": finished.observations.count - valid.count,
            "latencyMilliseconds": [
                "p50": Double(percentile(valid.map { UInt64($0 * 1_000_000) }, 0.50)) / 1_000_000,
                "p95": Double(percentile(valid.map { UInt64($0 * 1_000_000) }, 0.95)) / 1_000_000,
                "p99": Double(percentile(valid.map { UInt64($0 * 1_000_000) }, 0.99)) / 1_000_000,
            ],
            "observations": finished.observations.map { observation in
                [
                    "inputTimeNanoseconds": observation.inputTimeNanoseconds,
                    "presentedTimeNanoseconds": observation.presentedTimeNanoseconds as Any? ?? NSNull(),
                    "latencyMilliseconds": observation.latencyMilliseconds as Any? ?? NSNull(),
                    "valid": observation.valid,
                    "reason": observation.reason as Any? ?? NSNull(),
                ] as [String: Any]
            },
            "acceptanceNote": valid.count >= 1_000 && finished.observations.count == valid.count
                ? "eligible-for-reviewed-run"
                : "requires-at-least-1000-valid-observations-without-invalid-triggers",
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let descriptor = open(arguments.output.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain, code: Int(errno),
                userInfo: [NSFilePathErrorKey: arguments.output.path])
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        print(
            "valid=\(valid.count) invalid=\(finished.observations.count - valid.count) output=\(arguments.output.path)"
        )
    }
}
