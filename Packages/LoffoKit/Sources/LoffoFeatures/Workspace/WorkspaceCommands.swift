import AppKit
import LoffoDesignSystem
import LoffoDomain
import SwiftUI

struct FocusedWorkspaceActions {
    var openFolder: @MainActor () -> Void
    var openRecent: @MainActor (URL) -> Void
    var openQuickOpen: (@MainActor () -> Void)?
    var openCommandPalette: (@MainActor () -> Void)?
    var openSettings: (@MainActor () -> Void)?
    var openShortcuts: (@MainActor () -> Void)?
    var cycleTab: (@MainActor (TabDirection) -> Void)?
    var findInFile: (@MainActor () -> Void)?
    var findNext: (@MainActor () -> Void)?
    var findPrevious: (@MainActor () -> Void)?
    var searchInProject: (@MainActor () -> Void)?
    var goToLine: (@MainActor () -> Void)?
    var goToDefinition: (@MainActor () -> Void)?
    var copyForAI: (@MainActor () -> Void)?
    var copyUnreviewedForAI: (@MainActor () -> Void)?
    var addReviewNote: (@MainActor () -> Void)?
    var toggleReviewNotes: (@MainActor () -> Void)?
    var toggleWorktrees: (@MainActor () -> Void)?
    var pinCheckpoint: (@MainActor () -> Void)?
    var clearCheckpoint: (@MainActor () -> Void)?
    var nextUnreviewed: (@MainActor () -> Void)?
}

private struct FocusedWorkspaceActionsKey: FocusedValueKey {
    typealias Value = FocusedWorkspaceActions
}

extension FocusedValues {
    var focusedWorkspaceActions: FocusedWorkspaceActions? {
        get { self[FocusedWorkspaceActionsKey.self] }
        set { self[FocusedWorkspaceActionsKey.self] = newValue }
    }
}

@MainActor
public struct WorkspaceCommands: Commands {
    @FocusedValue(\.focusedWorkspaceActions) private var actions
    @ObservedObject private var recentProjects: RecentProjectsStore
    private let windowTracker: OpenWindowTracker
    @AppStorage("Loffo.appearance") private var appearanceRaw = AppearancePreference.system.rawValue
    @AppStorage("Loffo.language") private var languageRaw = AppLanguagePreference.system.rawValue
    @AppStorage("Loffo.softWrap") private var softWrap = false
    @AppStorage("Loffo.editorFontSize") private var editorFontSize: Double = Double(LoffoMetrics.codeSize)

    public init(
        recentProjects: RecentProjectsStore = RecentProjectsStore(),
        windowTracker: OpenWindowTracker = OpenWindowTracker()
    ) {
        _recentProjects = ObservedObject(wrappedValue: recentProjects)
        self.windowTracker = windowTracker
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.text("Settings…")) { actions?.openSettings?() }
                .keyboardShortcut(",", modifiers: [.command])
                .disabled(actions?.openSettings == nil)

            Button(L10n.text("Keyboard Shortcuts")) { actions?.openShortcuts?() }
                .keyboardShortcut("/", modifiers: [.command])
                .disabled(actions?.openShortcuts == nil)
        }

        CommandGroup(after: .newItem) {
            Button(L10n.text("Open Folder…")) { actions?.openFolder() }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(actions == nil)

            Menu(L10n.text("Open Recent")) {
                if recentProjects.entries.isEmpty {
                    Text(L10n.text("No Recent Projects"))
                } else {
                    ForEach(recentProjects.entries) { item in
                        Button(item.displayName) {
                            if let openRecent = actions?.openRecent {
                                openRecent(item.url)
                            } else {
                                windowTracker.openOrFocus(
                                    PendingWindowRequest(projectURL: item.url),
                                    preferNewWindow: true)
                            }
                        }
                    }
                    Divider()
                    Button(L10n.text("Clear Menu")) {
                        recentProjects.clear()
                    }
                }
            }

            Divider()
            Button(L10n.text("Quick Open File…")) { actions?.openQuickOpen?() }
                .keyboardShortcut("p", modifiers: [.command])
                .disabled(actions?.openQuickOpen == nil)

            Button(L10n.text("Command Palette…")) { actions?.openCommandPalette?() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(actions?.openCommandPalette == nil)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button(L10n.text("Copy for AI")) { actions?.copyForAI?() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(actions?.copyForAI == nil)

            Button(L10n.text("Copy Unreviewed Diffs for AI")) { actions?.copyUnreviewedForAI?() }
                .keyboardShortcut("c", modifiers: [.command, .option, .shift])
                .disabled(actions?.copyUnreviewedForAI == nil)

            Button(L10n.text("Add Review Note…")) { actions?.addReviewNote?() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(actions?.addReviewNote == nil)

            Button(L10n.text("Review Notes")) { actions?.toggleReviewNotes?() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(actions?.toggleReviewNotes == nil)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button(L10n.text("Find in File…")) { actions?.findInFile?() }
                .keyboardShortcut("f", modifiers: [.command])
                .disabled(actions?.findInFile == nil)

            Button(L10n.text("Find Next")) { actions?.findNext?() }
                .keyboardShortcut(KeyEquivalent("\u{F706}"), modifiers: [])
                .disabled(actions?.findNext == nil)

            Button(L10n.text("Find Previous")) { actions?.findPrevious?() }
                .keyboardShortcut(KeyEquivalent("\u{F706}"), modifiers: [.shift])
                .disabled(actions?.findPrevious == nil)

            Button(L10n.text("Search in Project…")) { actions?.searchInProject?() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(actions?.searchInProject == nil)

            Button(L10n.text("Go to Line…")) { actions?.goToLine?() }
                .keyboardShortcut("g", modifiers: [.command])
                .disabled(actions?.goToLine == nil)

            Button(L10n.text("Go to Definition")) { actions?.goToDefinition?() }
                .keyboardShortcut("j", modifiers: [.command, .control])
                .disabled(actions?.goToDefinition == nil)
        }

        CommandGroup(after: .toolbar) {
            Picker(L10n.text("Appearance"), selection: $appearanceRaw) {
                Text(L10n.text("System")).tag(AppearancePreference.system.rawValue)
                Text(L10n.text("Light")).tag(AppearancePreference.light.rawValue)
                Text(L10n.text("Dark")).tag(AppearancePreference.dark.rawValue)
            }

            Picker(
                L10n.text("Language"),
                selection: Binding(
                    get: { languageRaw },
                    set: { next in
                        LoffoLocalization.setPreference(
                            AppLanguagePreference(rawValue: next) ?? .system)
                        languageRaw = next
                    })
            ) {
                Text(L10n.text("System")).tag(AppLanguagePreference.system.rawValue)
                Text(L10n.text("English")).tag(AppLanguagePreference.english.rawValue)
                Text(L10n.text("Simplified Chinese")).tag(
                    AppLanguagePreference.simplifiedChinese.rawValue)
            }

            Toggle(L10n.text("Soft Wrap"), isOn: $softWrap)
                .keyboardShortcut("z", modifiers: [.option])

            Divider()

            Button(L10n.text("Zoom In")) {
                editorFontSize = min(Double(LoffoMetrics.maximumCodeSize), editorFontSize + 1)
            }
            .keyboardShortcut("+", modifiers: [.command])

            Button(L10n.text("Zoom Out")) {
                editorFontSize = max(Double(LoffoMetrics.minimumCodeSize), editorFontSize - 1)
            }
            .keyboardShortcut("-", modifiers: [.command])

            Button(L10n.text("Actual Size")) {
                editorFontSize = Double(LoffoMetrics.codeSize)
            }
            .keyboardShortcut("0", modifiers: [.command])

            Divider()

            Button(L10n.text("Switch Git Worktree…")) { actions?.toggleWorktrees?() }
                .keyboardShortcut("w", modifiers: [.command, .control])
                .disabled(actions?.toggleWorktrees == nil)

            Button(L10n.text("Pin Working Tree Checkpoint")) { actions?.pinCheckpoint?() }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(actions?.pinCheckpoint == nil)

            if actions?.clearCheckpoint != nil {
                Button(L10n.text("Clear Working Tree Checkpoint")) { actions?.clearCheckpoint?() }
            }

            Button(L10n.text("Next Unreviewed File")) { actions?.nextUnreviewed?() }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(actions?.nextUnreviewed == nil)
        }

        CommandGroup(after: .windowArrangement) {
            Button(L10n.text("Previous Tab")) { actions?.cycleTab?(.previous) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(actions?.cycleTab == nil)
            Button(L10n.text("Next Tab")) { actions?.cycleTab?(.next) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(actions?.cycleTab == nil)
        }
    }
}
