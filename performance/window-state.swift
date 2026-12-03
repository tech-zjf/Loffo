// Read-only WindowServer preflight. Output contains only the target's window geometry.
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

struct Display: Encodable {
    let id: UInt32
    let maximumFramesPerSecond: Int
    let currentModeHz: Double?
    let containsWindow: Bool
    let awake: Bool
}

struct Overlap: Encodable {
    let layer: Int
    let area: CGRect
    let ownedByTarget: Bool
    let windowNumber: Int
}

struct Window: Encodable {
    let number: Int
    let bounds: CGRect
    let overlaps: [Overlap]
    let displays: [Display]
}

struct Observation: Encodable {
    let pid: Int32
    let consoleAvailable: Bool
    let frontmost: Bool
    let foregroundSource: String
    let sampledAt: Date
    let windows: [Window]
    let documentTitlebars: [Titlebar]
}

struct ProcessUsage: Encodable {
    let pid: Int32
    let startedAt: UInt64
    let ownCPUTicks: UInt64
    let reapedChildCPUTicks: UInt64
    let physicalFootprintBytes: UInt64
    let residentBytes: UInt64
}

struct ProcessReadFailure: Encodable {
    let pid: Int32
    let error: Int32?
    let exited: Bool
}

struct ProcessUsageBatch: Encodable {
    var usage: [ProcessUsage] = []
    var failures: [ProcessReadFailure] = []
    let timebaseNumerator: UInt32
    let timebaseDenominator: UInt32
}

let arguments = Array(CommandLine.arguments.dropFirst())
let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
encoder.outputFormatting = [.sortedKeys]
if arguments.first == "--process-usage" {
    let pids = arguments.dropFirst().compactMap(Int32.init)
    guard !pids.isEmpty, pids.count == arguments.count - 1, pids.allSatisfy({ $0 > 0 }) else { exit(2) }
    var timebase = mach_timebase_info_data_t()
    guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0 else { exit(2) }
    var batch = ProcessUsageBatch(timebaseNumerator: timebase.numer, timebaseDenominator: timebase.denom)
    for pid in pids {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        if result != 0 {
            batch.failures.append(ProcessReadFailure(pid: pid, error: errno, exited: false))
        } else if usage.ri_proc_exit_abstime != 0 {
            batch.failures.append(ProcessReadFailure(pid: pid, error: nil, exited: true))
        } else {
            batch.usage.append(
                ProcessUsage(
                    pid: pid, startedAt: usage.ri_proc_start_abstime,
                    ownCPUTicks: usage.ri_user_time + usage.ri_system_time,
                    reapedChildCPUTicks: usage.ri_child_user_time + usage.ri_child_system_time,
                    physicalFootprintBytes: usage.ri_phys_footprint, residentBytes: usage.ri_resident_size))
        }
    }
    FileHandle.standardOutput.write(try encoder.encode(batch))
    FileHandle.standardOutput.write(Data([0x0a]))
    exit(0)
}
let session = CGSessionCopyCurrentDictionary() as NSDictionary?
let consoleAvailable =
    (session?[kCGSessionOnConsoleKey] as? Bool) == true
    && (session?["CGSSessionScreenIsLocked"] as? Bool) != true
if arguments == ["--session"] {
    print(consoleAvailable && CGDisplayIsAsleep(CGMainDisplayID()) == 0 ? "available" : "unavailable")
    exit(0)
}
if arguments == ["--displays"] {
    guard consoleAvailable else { exit(2) }
    for screen in NSScreen.screens {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else {
            continue
        }
        let bounds = CGDisplayBounds(id)
        let state = CGDisplayIsAsleep(id) == 0 ? "awake" : "asleep"
        print(
            "\(id) \(Int(bounds.width))×\(Int(bounds.height)) max \(screen.maximumFramesPerSecond) Hz \(state)"
        )
    }
    exit(0)
}
let activate = arguments.count == 2 && arguments.last == "--activate-once"
guard arguments.count == 1 || activate, let first = arguments.first, let pid = Int32(first), pid > 0 else {
    throw CocoaError(.validationMissingMandatoryProperty)
}
if activate {
    guard consoleAvailable, CGDisplayIsAsleep(CGMainDisplayID()) == 0,
        let target = NSRunningApplication(processIdentifier: pid)
    else { exit(2) }
    print(target.activate(options: []) ? "requested" : "declined")
    exit(0)
}
guard
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
else {
    throw CocoaError(.fileReadUnknown)
}

/// AX identifies the native traffic-light controls belonging to a document window.
/// Some apps host these controls on a separate layer-zero WindowServer surface.
struct Titlebar: Encodable {
    let documentNumber: Int
    let buttonBounds: [CGRect]
}

func documentTitlebars(pid: pid_t, items: [[String: Any]]) -> [Titlebar] {
    let owned = items.compactMap { item -> (number: Int, bounds: CGRect)? in
        guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
            (item[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
            let number = item[kCGWindowNumber as String] as? Int,
            let dictionary = item[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: dictionary)
        else { return nil }
        return (number, bounds)
    }
    guard owned.count >= 2, AXIsProcessTrusted() else { return [] }
    func attribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
    func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute),
            CFGetTypeID(position) == AXValueGetTypeID(),
            let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(position, to: AXValue.self), .cgPoint, &point),
            AXValueGetValue(unsafeDowncast(size, to: AXValue.self), .cgSize, &dimensions)
        else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
    var titlebars: [Titlebar] = []
    for window in windows {
        guard let document = frame(window),
            let surface = owned.first(where: { $0.bounds.equalTo(document) })
        else { continue }
        let buttons = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute].compactMap
        {
            name -> CGRect? in
            guard let value = attribute(window, name), CFGetTypeID(value) == AXUIElementGetTypeID()
            else { return nil }
            return frame(unsafeDowncast(value, to: AXUIElement.self))
        }
        guard buttons.count == 3 else { continue }
        titlebars.append(Titlebar(documentNumber: surface.number, buttonBounds: buttons))
    }
    return titlebars
}

let titlebars = documentTitlebars(pid: pid, items: list)
var above: [(bounds: CGRect, layer: Int, ownedByTarget: Bool, number: Int)] = []
var windows: [Window] = []
for item in list {
    guard let geometry = item[kCGWindowBounds as String] as? NSDictionary,
        let bounds = CGRect(dictionaryRepresentation: geometry),
        bounds.width > 0, bounds.height > 0,
        (item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0
    else { continue }
    let layer = (item[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
    let ownedByTarget = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
    if ownedByTarget, layer == 0, let number = item[kCGWindowNumber as String] as? Int {
        let displays = NSScreen.screens.compactMap { screen -> Display? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
                CGDisplayBounds(id).intersects(bounds)
            else { return nil }
            let refresh = CGDisplayCopyDisplayMode(id)?.refreshRate
            return Display(
                id: id, maximumFramesPerSecond: screen.maximumFramesPerSecond,
                currentModeHz: refresh.flatMap { $0 > 0 ? $0 : nil },
                containsWindow: CGDisplayBounds(id).contains(bounds), awake: CGDisplayIsAsleep(id) == 0)
        }
        windows.append(
            Window(
                number: number, bounds: bounds,
                overlaps: above.compactMap {
                    let area = $0.bounds.intersection(bounds)
                    return area.isEmpty
                        ? nil
                        : Overlap(
                            layer: $0.layer, area: area, ownedByTarget: $0.ownedByTarget,
                            windowNumber: $0.number)
                },
                displays: displays))
    }
    above.append((bounds, layer, ownedByTarget, (item[kCGWindowNumber as String] as? Int) ?? -1))
}

let foreground = NSWorkspace.shared.frontmostApplication
let frontmost = foreground?.processIdentifier == pid
let foregroundSource: String
if frontmost {
    foregroundSource = "target"
} else if let foreground {
    switch foreground.bundleIdentifier {
    case "com.openai.codex": foregroundSource = "automation-host"
    case "com.apple.dock", "com.apple.WindowManager", "com.apple.loginwindow": foregroundSource = "system"
    default: foregroundSource = "another-application"
    }
} else {
    foregroundSource = "unavailable"
}
let observation = Observation(
    pid: pid, consoleAvailable: consoleAvailable, frontmost: frontmost, foregroundSource: foregroundSource,
    sampledAt: Date(), windows: windows, documentTitlebars: titlebars)
FileHandle.standardOutput.write(try encoder.encode(observation))
FileHandle.standardOutput.write(Data([0x0a]))
