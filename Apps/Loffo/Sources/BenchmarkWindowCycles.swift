import AppKit
import Darwin
import LoffoFeatures

/// SIGUSR2 advances one step only in an explicitly requested retained-window trial.
@MainActor final class BenchmarkWindowCycles {
    private let directory: URL
    private let open: () -> Void
    private let resources: () async -> [String: Int]
    private var signalSource: DispatchSourceSignal?
    private var step = 0
    var finished: Bool { step == 21 }
    private var busy = false
    private final class Retired {
        weak var model: WorkspaceModel?
        weak var window: NSWindow?
        init(model: WorkspaceModel, window: NSWindow) {
            self.model = model
            self.window = window
        }
    }
    private var retired: [Retired] = []

    func checkpoint() async -> [String: Int] {
        var values = await resources()
        values["closedModelsAlive"] = retired.filter { $0.model != nil }.count
        values["closedWindowsAlive"] = retired.filter { $0.window != nil }.count
        values["closedWindowsVisible"] = retired.filter { $0.window?.isVisible == true }.count
        return values
    }

    init(directory: URL, open: @escaping () -> Void, resources: @escaping () async -> [String: Int]) {
        self.directory = directory
        self.open = open
        self.resources = resources
        signal(SIGUSR2, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.advance() }
        }
        signalSource = source
        source.resume()
    }

    private func advance() {
        guard !busy, step <= 20 else { return }
        busy = true
        let closing = step.isMultiple(of: 2)
        let url = directory.appendingPathComponent(String(format: "step-%02d.json", step))
        Task {
            defer { busy = false }
            if closing {
                guard let target = BenchmarkProbe.removeCyclingWindow() else {
                    BenchmarkProbe.reportCycleFailure(to: url, reason: "Missing cycling window.")
                    return
                }
                retired.append(Retired(model: target.model, window: target.window))
                target.window.performClose(nil)
            } else {
                open()
            }

            let deadline = ContinuousClock.now + .seconds(75)
            while ContinuousClock.now < deadline {
                if BenchmarkProbe.cyclePlacementReady(closing: closing) {
                    let values = await checkpoint()
                    if BenchmarkProbe.recordCycle(to: url, closing: closing, resources: values) {
                        step += 1
                        return
                    }
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            BenchmarkProbe.reportCycleFailure(to: url, reason: "Retained-window preflight expired.")
        }
    }
}
