import AppKit
import Foundation
import SwiftUI

public struct InstalledExternalEditor: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case antigravity
        case cursor
        case windsurf
        case trae
        case vscode
        case zed
        case xcode
        case intellij
        case webstorm
        case pycharm
        case goland
        case rustrover

        public var bundleIdentifiers: [String] {
            switch self {
            case .antigravity:
                ["com.google.antigravity", "com.google.Antigravity"]
            case .cursor:
                ["com.todesktop.230313mzl4w4u92"]
            case .windsurf:
                ["com.exafunction.windsurf"]
            case .trae:
                ["com.trae.app", "cn.trae.app"]
            case .vscode:
                ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
            case .zed:
                ["dev.zed.Zed", "dev.zed.Zed-Preview"]
            case .xcode:
                ["com.apple.dt.Xcode"]
            case .intellij:
                ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]
            case .webstorm:
                ["com.jetbrains.WebStorm"]
            case .pycharm:
                ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]
            case .goland:
                ["com.jetbrains.goland"]
            case .rustrover:
                ["com.jetbrains.rustrover"]
            }
        }

        public var fallbackAppName: String? {
            switch self {
            case .antigravity: "Antigravity.app"
            case .cursor: "Cursor.app"
            case .windsurf: "Windsurf.app"
            case .trae: "Trae.app"
            default: nil
            }
        }

        public var displayName: String {
            switch self {
            case .antigravity: "Antigravity"
            case .cursor: "Cursor"
            case .windsurf: "Windsurf"
            case .trae: "Trae"
            case .vscode: "VS Code"
            case .zed: "Zed"
            case .xcode: "Xcode"
            case .intellij: "IntelliJ IDEA"
            case .webstorm: "WebStorm"
            case .pycharm: "PyCharm"
            case .goland: "GoLand"
            case .rustrover: "RustRover"
            }
        }

        public var urlScheme: String? {
            switch self {
            case .antigravity: "antigravity"
            case .cursor: "cursor"
            case .windsurf: "windsurf"
            case .trae: "trae"
            case .vscode: "vscode"
            case .zed: "zed"
            case .xcode, .intellij, .webstorm, .pycharm, .goland, .rustrover: nil
            }
        }
    }

    public var id: String { kind.rawValue }
    public let kind: Kind
    public let appURL: URL
}

public struct InstalledExternalTerminal: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case ghostty
        case iterm2
        case warp
        case kitty
        case wezterm
        case alacritty
        case terminal

        public var bundleIdentifiers: [String] {
            switch self {
            case .ghostty: ["com.mitchellh.ghostty"]
            case .iterm2: ["com.googlecode.iterm2"]
            case .warp: ["dev.warp.Warp-Stable", "dev.warp.Warp"]
            case .kitty: ["net.kovidgoyal.kitty"]
            case .wezterm: ["com.github.wez.wezterm"]
            case .alacritty: ["org.alacritty"]
            case .terminal: ["com.apple.Terminal"]
            }
        }

        public var displayName: String {
            switch self {
            case .ghostty: "Ghostty"
            case .iterm2: "iTerm"
            case .warp: "Warp"
            case .kitty: "kitty"
            case .wezterm: "WezTerm"
            case .alacritty: "Alacritty"
            case .terminal: "Terminal"
            }
        }
    }

    public var id: String { kind.rawValue }
    public let kind: Kind
    public let appURL: URL
}

@MainActor public enum ExternalAppLauncher {
    private struct Cache {
        var editors: [InstalledExternalEditor]
        var terminals: [InstalledExternalTerminal]
        var capturedAt: ContinuousClock.Instant
    }

    private static var cache: Cache?
    private static var activationObserver: NSObjectProtocol?
    private static let cacheTTL: Duration = .seconds(60)

    public static func invalidateCache() {
        cache = nil
    }

    private static func ensureCache() -> Cache {
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    cache = nil
                }
            }
        }
        let now = ContinuousClock.now
        if let existing = cache, now - existing.capturedAt < cacheTTL {
            return existing
        }
        let fresh = Cache(
            editors: probeInstalledEditors(),
            terminals: probeInstalledTerminals(),
            capturedAt: now)
        cache = fresh
        return fresh
    }

    public static func installedEditors() -> [InstalledExternalEditor] {
        ensureCache().editors
    }

    public static func installedTerminals() -> [InstalledExternalTerminal] {
        ensureCache().terminals
    }

    private static func probeInstalledEditors() -> [InstalledExternalEditor] {
        InstalledExternalEditor.Kind.allCases.compactMap { kind in
            for bundleID in kind.bundleIdentifiers {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    return InstalledExternalEditor(kind: kind, appURL: url)
                }
            }
            if let fallback = kind.fallbackAppName {
                for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
                    let candidate = URL(fileURLWithPath: dir).appendingPathComponent(fallback)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        return InstalledExternalEditor(kind: kind, appURL: candidate)
                    }
                }
            }
            return nil
        }
    }

    private static func probeInstalledTerminals() -> [InstalledExternalTerminal] {
        InstalledExternalTerminal.Kind.allCases.compactMap { kind in
            for bundleID in kind.bundleIdentifiers {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                    return InstalledExternalTerminal(kind: kind, appURL: url)
                }
            }
            return nil
        }
    }

    public static let preferredTerminalDefaultsKey = "Loffo.preferredTerminal"
    public static let preferredEditorDefaultsKey = "Loffo.preferredEditor"

    public static func preferredTerminal() -> InstalledExternalTerminal? {
        let installed = installedTerminals()
        if let saved = UserDefaults.standard.string(forKey: preferredTerminalDefaultsKey),
            !saved.isEmpty,
            let match = installed.first(where: { $0.id == saved })
        {
            return match
        }
        return installed.first
    }

    public static func preferredEditor() -> InstalledExternalEditor? {
        let installed = installedEditors()
        if let saved = UserDefaults.standard.string(forKey: preferredEditorDefaultsKey),
            !saved.isEmpty,
            let match = installed.first(where: { $0.id == saved })
        {
            return match
        }
        return installed.first
    }

    public static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public static func openInDefaultApp(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    public static func openDirectory(_ directoryURL: URL, in terminal: InstalledExternalTerminal) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(
            [directoryURL.standardizedFileURL],
            withApplicationAt: terminal.appURL,
            configuration: config)
    }

    public static func open(
        file fileURL: URL, line: Int? = nil, in editor: InstalledExternalEditor
    ) {
        if let scheme = editor.kind.urlScheme {
            let cleanPath = fileURL.standardizedFileURL.path
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "?#")
            if let encodedPath = cleanPath.addingPercentEncoding(withAllowedCharacters: allowed) {
                let lineSuffix = line.map { ":\(max(1, $0)):1" } ?? ""
                if let deepLink = URL(string: "\(scheme)://file\(encodedPath)\(lineSuffix)"),
                    NSWorkspace.shared.open(deepLink)
                {
                    return
                }
            }
        }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([fileURL], withApplicationAt: editor.appURL, configuration: config)
    }
}

struct ExternalFileActionsMenu: View {
    let rootURL: URL?
    let relativePath: String
    var isDirectory: Bool = false
    var line: Int? = nil
    var onCopyForAI: (() -> Void)? = nil

    private var resolvedFileURL: URL? {
        rootURL?.appendingPathComponent(relativePath)
    }

    private var terminalTargetDirectory: URL? {
        guard let target = resolvedFileURL else { return rootURL }
        return isDirectory ? target : target.deletingLastPathComponent()
    }

    var body: some View {
        Button(L10n.text("Copy Relative Path")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(relativePath, forType: .string)
        }

        if !isDirectory, let line, line >= 1 {
            Button(L10n.text("Copy Path:Line")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(relativePath):L\(line)", forType: .string)
            }
        }

        if let fileURL = resolvedFileURL {
            Button(L10n.text("Copy Full Path")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fileURL.path, forType: .string)
            }
        }

        if !isDirectory, let onCopyForAI {
            Button(L10n.text("Copy File for AI")) {
                onCopyForAI()
            }
        }

        if let fileURL = resolvedFileURL {
            Divider()

            Button(L10n.text("Reveal in Finder")) {
                ExternalAppLauncher.revealInFinder(fileURL)
            }

            if let dirURL = terminalTargetDirectory {
                let terminals = ExternalAppLauncher.installedTerminals()
                if let primaryTerminal = terminals.first {
                    Button(L10n.format("Open in %@", primaryTerminal.kind.displayName)) {
                        ExternalAppLauncher.openDirectory(dirURL, in: primaryTerminal)
                    }
                    if terminals.count > 1 {
                        Menu(L10n.text("Open in Terminal")) {
                            ForEach(terminals) { term in
                                Button(term.kind.displayName) {
                                    ExternalAppLauncher.openDirectory(dirURL, in: term)
                                }
                            }
                        }
                    }
                }
            }

            let editors = ExternalAppLauncher.installedEditors()
            ForEach(editors) { editor in
                Button(L10n.format("Open in %@", editor.kind.displayName)) {
                    ExternalAppLauncher.open(
                        file: fileURL, line: isDirectory ? nil : line, in: editor)
                }
            }

            if !isDirectory {
                Button(L10n.text("Open with Default App")) {
                    ExternalAppLauncher.openInDefaultApp(fileURL)
                }
            }
        }
    }
}
