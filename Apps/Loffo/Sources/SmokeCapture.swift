#if DEBUG
    import AppKit
    import LoffoFeatures

    /// Developer-only capture of this application's own hierarchy after model and native text agree.
    @MainActor enum SmokeCapture {
        static weak var model: WorkspaceModel?
        static var simulateMemoryPressure: (@MainActor () async -> [String: [String: Int]])?
        private static var observer: NSObjectProtocol?
        static func scheduleIfRequested() {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--preview-session") {
                observer = DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name("app.loffo.debug-preview"),
                    object: String(ProcessInfo.processInfo.processIdentifier), queue: .main
                ) { notification in
                    let command = notification.userInfo?["command"] as? String
                    let destination = notification.userInfo?["destination"] as? String
                    MainActor.assumeIsolated {
                        if let command,
                            ["filter", "type-filter", "submit-filter", "escape-filter"].contains(command)
                        {
                            performInput(command, text: destination)
                        }
                        if command == "toggle-markdown-preview",
                            let window = NSApp.windows.first(where: { $0.isVisible }),
                            let event = NSEvent.keyEvent(
                                with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber,
                                context: nil, characters: "V", charactersIgnoringModifiers: "v",
                                isARepeat: false,
                                keyCode: 9)
                        {
                            print(
                                "INPUT: Markdown preview shortcut handled=\(window.performKeyEquivalent(with: event))"
                            )
                        }
                        if command == "resize", let destination,
                            let window = NSApp.windows.first(where: { $0.isVisible })
                        {
                            let parts = destination.split(separator: "x").compactMap { Double($0) }
                            if parts.count == 2,
                                (Double(WorkspaceView.minimumWindowSize.width)...1920).contains(parts[0]),
                                (Double(WorkspaceView.minimumWindowSize.height)...1080).contains(parts[1])
                            {
                                window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                                window.center()
                            }
                        }
                        if command == "open-settings" {
                            NotificationCenter.default.post(
                                name: Notification.Name("app.loffo.debug-workspace-action"),
                                object: "open-settings-appearance")
                        }
                        if command == "open-shortcuts" {
                            NotificationCenter.default.post(
                                name: Notification.Name("app.loffo.debug-workspace-action"),
                                object: "open-settings-shortcuts")
                        }
                        if command == "command-palette" {
                            NotificationCenter.default.post(
                                name: Notification.Name("app.loffo.debug-workspace-action"),
                                object: "open-command-palette")
                        }
                        if command == "project-search",
                            let window = NSApp.windows.first(where: { $0.isVisible }),
                            let event = NSEvent.keyEvent(
                                with: .keyDown, location: .zero, modifierFlags: [.command],
                                timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.windowNumber,
                                context: nil, characters: "3", charactersIgnoringModifiers: "3",
                                isARepeat: false,
                                keyCode: 20)
                        {
                            _ = window.performKeyEquivalent(with: event)
                        }
                        if command == "scroll-markdown-to" {
                            NotificationCenter.default.post(
                                name: Notification.Name("app.loffo.debug-scroll-mermaid"),
                                object: nil)
                        }
                        if command == "open-git-log" { model?.setGitLogPresented(true) }
                        if command == "close-git-log" { model?.setGitLogPresented(false) }
                        if command == "flash-scrollbars",
                            let view = NSApp.windows.first(where: { $0.isVisible })?.contentView
                        {
                            for scroll in descendants(view).compactMap({ $0 as? NSScrollView }) {
                                scroll.flashScrollers()
                                print(
                                    "SCROLLER: frame=\(scroll.frame) overlay=\(scroll.scrollerStyle == .overlay) borderless=\(scroll.borderType == .noBorder)"
                                )
                            }
                        }
                        if command == "diff" { model?.setDiff(true) }
                        if command == "reload-changes" { model?.refreshFiles(immediate: true) }
                        if command == "next-change" { model?.navigateHunk(1) }
                        if command == "toggle-context" { model?.toggleContext() }
                        if command == "scroll-right" || command == "scroll-left",
                            let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                            let text = descendants(view).compactMap({ $0 as? NSTextView }).first,
                            let scroll = text.enclosingScrollView
                        {
                            var origin = scroll.contentView.bounds.origin
                            origin.x = command == "scroll-right" ? 180 : 0
                            scroll.contentView.scroll(to: origin)
                            scroll.reflectScrolledClipView(scroll.contentView)
                        }
                        if command == "scroll-down",
                            let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                            let text = descendants(view).compactMap({ $0 as? NSTextView }).first,
                            let scroll = text.enclosingScrollView
                        {
                            var origin = scroll.contentView.bounds.origin
                            origin.y = 220
                            scroll.contentView.scroll(to: origin)
                            scroll.reflectScrolledClipView(scroll.contentView)
                        }
                        if command == "scroll-to", let destination, let y = Double(destination), y.isFinite,
                            let view = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                            let text = descendants(view).compactMap({ $0 as? NSTextView }).first,
                            let scroll = text.enclosingScrollView
                        {
                            let clip = scroll.contentView
                            let origin = clip.constrainBoundsRect(
                                NSRect(origin: NSPoint(x: 0, y: max(0, y)), size: clip.bounds.size)
                            ).origin
                            clip.scroll(to: origin)
                            scroll.reflectScrolledClipView(clip)
                        }
                        if command == "files" { model?.setDiff(false) }
                        if command == "benchmark-capture", let destination, destination.hasPrefix("/") {
                            BenchmarkProbe.captureNow(to: URL(fileURLWithPath: destination))
                        }
                        if command == "memory-pressure", let destination, destination.hasPrefix("/") {
                            let before = model?.presentation?.text
                            Task {
                                let caches = await simulateMemoryPressure?() ?? [:]
                                let after = model?.presentation?.text
                                let nativeMatches =
                                    model.flatMap { BenchmarkProbe.nativeTextMatches($0) }
                                    ?? (NSApp.windows.first(where: { $0.isVisible })?.contentView
                                        .map { view in
                                            descendants(view).compactMap { $0 as? NSTextView }
                                                .contains { after != nil && $0.string == after }
                                        } ?? false)
                                let report: [String: Any] = [
                                    "caches": caches,
                                    "activeTextUnchanged": before != nil && before == after,
                                    "nativeTextMatches": nativeMatches,
                                    "activeTextBytes": after?.utf8.count ?? 0,
                                ]
                                do {
                                    let data = try JSONSerialization.data(
                                        withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                                    try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
                                } catch { print("MEMORY PRESSURE PROBE FAILED: \(error)") }
                            }
                        }
                        if command == "project", let destination, destination.hasPrefix("/"), let model {
                            let selected = model.selected
                            Task {
                                await model.open(URL(fileURLWithPath: destination))
                                model.setDiff(false)
                                if let selected, model.files.contains(where: { $0.path == selected }) {
                                    model.select(selected)
                                } else if let first = model.files.first {
                                    model.select(first.path)
                                }
                            }
                        }
                        if command == "select", let destination,
                            model?.files.contains(where: { $0.path == destination }) == true
                        {
                            measureSwitch(to: destination)
                        }
                        if command == "split-select", let destination,
                            model?.files.contains(where: { $0.path == destination }) == true
                        {
                            model?.openInSideGroupForCapture(path: destination)
                        }
                        if command == "split-graph" {
                            model?.placeGraphToSideForCapture()
                        }
                        if let command, ["capture", "capture-popover", "capture-window"].contains(command),
                            let destination
                        {
                            let window: NSWindow?
                            if command == "capture-popover" {
                                let workspace = NSApp.windows.first {
                                    $0.isVisible && $0.parent == nil && $0.canBecomeMain
                                }
                                window = workspace?.childWindows?.first(where: { $0.isVisible })
                            } else {
                                window = NSApp.windows.first(where: { $0.isVisible })
                            }
                            let targetView: NSView? =
                                command == "capture-window"
                                ? (window?.contentView?.superview ?? window?.contentView)
                                : window?.contentView
                            guard let view = targetView else { return }
                            view.layoutSubtreeIfNeeded()
                            capture(
                                view, to: URL(fileURLWithPath: destination),
                                textViews: descendants(view).compactMap { $0 as? NSTextView })
                        }
                    }
                }
                print("PREVIEW: pid=\(ProcessInfo.processInfo.processIdentifier)")
            }
            guard let index = arguments.firstIndex(of: "--smoke-screenshot"), arguments.count > index + 1
            else { return }
            let destination = URL(fileURLWithPath: arguments[index + 1])
            Task {
                for _ in 0..<200 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let model else { continue }
                    let target: String?
                    if let scope = arguments.firstIndex(of: "--smoke-staging"),
                        arguments.indices.contains(scope + 1),
                        let path = arguments.firstIndex(of: "--file"), arguments.indices.contains(path + 1)
                    {
                        target =
                            model.stagingCapture(scope: arguments[scope + 1], path: arguments[path + 1])?.text
                    } else {
                        target = model.isUpdating ? nil : model.presentation?.text
                    }
                    guard let target,
                        let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
                        let view = window.contentView
                    else { continue }
                    view.layoutSubtreeIfNeeded()
                    let textViews = descendants(view).compactMap { $0 as? NSTextView }
                    guard textViews.contains(where: { $0.string.utf8.elementsEqual(target.utf8) }),
                        model.showsDiff == arguments.contains("--diff")
                    else { continue }
                    // Allow viewport layout to settle before sampling geometry.
                    try? await Task.sleep(for: .milliseconds(300))
                    capture(view, to: destination, textViews: textViews)
                    if !arguments.contains("--preview-session") { NSApp.terminate(nil) }
                    return
                }
                print(
                    "SMOKE FAILED: model/native text did not converge; error=\(model?.captureError ?? "none")"
                )
                if !arguments.contains("--preview-session") { NSApp.terminate(nil) }
            }
        }
        private static func performInput(_ command: String, text: String?) {
            guard let window = NSApp.windows.first(where: { $0.isVisible }), let view = window.contentView
            else { return }
            if command == "filter" {
                guard
                    let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [.command],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: "p", charactersIgnoringModifiers: "p", isARepeat: false,
                        keyCode: 35)
                else { return }
                print("INPUT: command-p handled=\(window.performKeyEquivalent(with: event))")
            } else if command == "type-filter", let text {
                guard
                    let field = descendants(view).compactMap({ $0 as? NSTextField }).first(where: {
                        $0.isEditable
                    })
                else {
                    print("INPUT FAILED: no filter field")
                    return
                }
                window.makeFirstResponder(field)
                guard let editor = field.currentEditor() as? NSTextView else { return }
                editor.insertText(
                    text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                print("INPUT: filter=\(text)")
            } else {
                let escape = command == "escape-filter"
                let character = escape ? "\u{1b}" : "\r"
                if let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: character, charactersIgnoringModifiers: character,
                    isARepeat: false, keyCode: escape ? 53 : 36)
                {
                    window.sendEvent(event)
                }
                print("INPUT: \(command)")
            }
        }

        private static func measureSwitch(to path: String) {
            guard let model else { return }
            let start = ContinuousClock.now
            model.select(path)
            let warm = model.presentation != nil
            Task {
                for _ in 0..<400 {
                    try? await Task.sleep(for: .milliseconds(5))
                    guard model.selected == path else { return }
                    guard let presentation = model.presentation,
                        let view = NSApp.windows.first(where: { $0.isVisible })?.contentView
                    else { continue }
                    view.layoutSubtreeIfNeeded()
                    let texts = descendants(view).compactMap { $0 as? NSTextView }
                    if texts.contains(where: { $0.string.utf8.elementsEqual(presentation.text.utf8) }) {
                        print("SWITCH: path=\(path) warm=\(warm) nativeTextReady=\(start.duration(to: .now))")
                        return
                    }
                }
                print("SWITCH FAILED: \(path)")
            }
        }

        private static func capture(_ view: NSView, to destination: URL, textViews: [NSTextView]) {
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            do {
                guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
                try data.write(to: destination)
                print(
                    "SMOKE: screenshot=\(destination.path) textViews=\(textViews.count) characters=\(textViews.reduce(0) { $0 + $1.string.count }) textKit2=\(textViews.allSatisfy { $0.textLayoutManager != nil }) scrollY=\(textViews.first?.enclosingScrollView?.contentView.bounds.minY ?? -1)"
                )
            } catch { print("SMOKE FAILED: \(error)") }
        }
        private static func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
    }
#endif
