import SwiftUI

private struct WorkspaceOpenFolderActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct WorkspaceCycleTabKey: FocusedValueKey {
    typealias Value = @MainActor (TabDirection) -> Void
}

extension FocusedValues {
    var workspaceOpenFolder: (@MainActor () -> Void)? {
        get { self[WorkspaceOpenFolderActionKey.self] }
        set { self[WorkspaceOpenFolderActionKey.self] = newValue }
    }

    var workspaceCycleTab: (@MainActor (TabDirection) -> Void)? {
        get { self[WorkspaceCycleTabKey.self] }
        set { self[WorkspaceCycleTabKey.self] = newValue }
    }
}

public struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspaceOpenFolder) private var openFolder
    @FocusedValue(\.workspaceCycleTab) private var cycleTab

    public init() {}

    public var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(L10n.text("Open Folder…")) { openFolder?() }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(openFolder == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button(L10n.text("Previous Tab")) { cycleTab?(.previous) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(cycleTab == nil)
            Button(L10n.text("Next Tab")) { cycleTab?(.next) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(cycleTab == nil)
        }
    }
}
