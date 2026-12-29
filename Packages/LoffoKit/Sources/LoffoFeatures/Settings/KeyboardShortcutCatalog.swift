import Foundation

enum WorkspaceSettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general
    case appearance
    case reading
    case externalTools
    case shortcuts

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance & Themes"
        case .reading: "Reading & Diff"
        case .externalTools: "External Tools"
        case .shortcuts: "Keyboard Shortcuts"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .reading: "doc.text"
        case .externalTools: "arrow.up.forward.app"
        case .shortcuts: "keyboard"
        }
    }
}

enum ShortcutCategory: String, CaseIterable, Identifiable, Hashable {
    case navigation
    case search
    case diffReview
    case aiWorkflow
    case viewAndWindow

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .navigation: "Navigation"
        case .search: "Search"
        case .diffReview: "Diff Review"
        case .aiWorkflow: "AI Workflow"
        case .viewAndWindow: "View & Window"
        }
    }
}

struct KeyboardShortcutEntry: Identifiable, Hashable {
    let id: String
    let category: ShortcutCategory
    let titleKey: String
    let subtitleKey: String
    let keys: String
    let keywords: String
}

enum KeyboardShortcutCatalog {
    static let all: [KeyboardShortcutEntry] = [
        // Navigation
        KeyboardShortcutEntry(
            id: "quick-open",
            category: .navigation,
            titleKey: "Quick Open File…",
            subtitleKey: "Jump to any project file by name or path:line.",
            keys: "⌘P",
            keywords: "quick open file path line 快速打开 文件"),
        KeyboardShortcutEntry(
            id: "command-palette",
            category: .navigation,
            titleKey: "Command Palette…",
            subtitleKey: "Run any workspace command or switch modes from the keyboard.",
            keys: "⇧⌘P",
            keywords: "command palette actions 命令面板"),
        KeyboardShortcutEntry(
            id: "go-to-line",
            category: .navigation,
            titleKey: "Go to Line…",
            subtitleKey: "Jump directly to a source line number in code or diff views.",
            keys: "⌘G",
            keywords: "go to line jump 跳转到行"),
        KeyboardShortcutEntry(
            id: "go-to-definition",
            category: .navigation,
            titleKey: "Go to Definition",
            subtitleKey: "Resolve the selected symbol or ⌘+Click any path or identifier.",
            keys: "⌃⌘J",
            keywords: "go to definition symbol click 跳转定义"),
        KeyboardShortcutEntry(
            id: "switch-worktree",
            category: .navigation,
            titleKey: "Switch Git Worktree…",
            subtitleKey: "Inspect active worktrees and focus or open another window.",
            keys: "⌃⌘W",
            keywords: "worktree git branch switch 工作树 分支"),
        KeyboardShortcutEntry(
            id: "prev-tab",
            category: .navigation,
            titleKey: "Previous Tab",
            subtitleKey: "Switch to the previous open tab in the focused editor group.",
            keys: "⇧⌘[",
            keywords: "previous tab switch 上一个标签"),
        KeyboardShortcutEntry(
            id: "next-tab",
            category: .navigation,
            titleKey: "Next Tab",
            subtitleKey: "Switch to the next open tab in the focused editor group.",
            keys: "⇧⌘]",
            keywords: "next tab switch 下一个标签"),

        // Search
        KeyboardShortcutEntry(
            id: "find-in-file",
            category: .search,
            titleKey: "Find in File…",
            subtitleKey: "Search inside the current file or both side-by-side diff columns.",
            keys: "⌘F",
            keywords: "find in file regex 文件内查找 搜索"),
        KeyboardShortcutEntry(
            id: "find-next",
            category: .search,
            titleKey: "Find Next",
            subtitleKey: "Move to the next match in the active document.",
            keys: "F3",
            keywords: "find next match 下一个匹配"),
        KeyboardShortcutEntry(
            id: "find-previous",
            category: .search,
            titleKey: "Find Previous",
            subtitleKey: "Move to the previous match in the active document.",
            keys: "⇧F3",
            keywords: "find previous match 上一个匹配"),
        KeyboardShortcutEntry(
            id: "search-in-project",
            category: .search,
            titleKey: "Search in Project…",
            subtitleKey: "Trigram-accelerated full-repository text and regex search.",
            keys: "⇧⌘F",
            keywords: "search project grep regex 全仓搜索 全局搜索"),

        // Diff Review
        KeyboardShortcutEntry(
            id: "next-change",
            category: .diffReview,
            titleKey: "Next change",
            subtitleKey: "Jump to the next diff hunk in the active comparison.",
            keys: "⌥↓",
            keywords: "next hunk change diff 下一处变更"),
        KeyboardShortcutEntry(
            id: "previous-change",
            category: .diffReview,
            titleKey: "Previous change",
            subtitleKey: "Jump to the previous diff hunk in the active comparison.",
            keys: "⌥↑",
            keywords: "previous hunk change diff 上一处变更"),
        KeyboardShortcutEntry(
            id: "mark-reviewed",
            category: .diffReview,
            titleKey: "Mark as reviewed",
            subtitleKey: "Mark the exact currently displayed version of this file reviewed.",
            keys: "⌥⌘R",
            keywords: "mark reviewed 已审阅"),
        KeyboardShortcutEntry(
            id: "next-unreviewed",
            category: .diffReview,
            titleKey: "Next Unreviewed File",
            subtitleKey: "Jump to the next changed file that has not been reviewed yet.",
            keys: "⌥⌘↓",
            keywords: "next unreviewed file 下一个未审"),

        // AI Workflow
        KeyboardShortcutEntry(
            id: "pin-checkpoint",
            category: .aiWorkflow,
            titleKey: "Pin Working Tree Checkpoint",
            subtitleKey: "Snapshot dirty files in memory to isolate the next AI agent turn.",
            keys: "⌥⌘K",
            keywords: "checkpoint pin baseline ai agent 检查点 增量"),
        KeyboardShortcutEntry(
            id: "copy-for-ai",
            category: .aiWorkflow,
            titleKey: "Copy for AI",
            subtitleKey: "Copy the selected lines or focused hunk with path and line metadata.",
            keys: "⇧⌘C",
            keywords: "copy ai snippet prompt 复制给AI"),
        KeyboardShortcutEntry(
            id: "copy-unreviewed-ai",
            category: .aiWorkflow,
            titleKey: "Copy Unreviewed Diffs for AI",
            subtitleKey: "Export all remaining unreviewed diffs as one bounded prompt.",
            keys: "⌥⇧⌘C",
            keywords: "copy unreviewed diffs prompt ai 批量复制未审"),
        KeyboardShortcutEntry(
            id: "add-review-note",
            category: .aiWorkflow,
            titleKey: "Add Review Note…",
            subtitleKey: "Attach a local read-only review note to the current line selection.",
            keys: "⇧⌘N",
            keywords: "add review note feedback 审阅批注"),
        KeyboardShortcutEntry(
            id: "toggle-review-notes",
            category: .aiWorkflow,
            titleKey: "Review Notes",
            subtitleKey: "Inspect queued review notes and copy them as a structured prompt.",
            keys: "⌥⌘N",
            keywords: "review notes popover list 审阅批注列表"),

        // View & Window
        KeyboardShortcutEntry(
            id: "open-folder",
            category: .viewAndWindow,
            titleKey: "Open Folder…",
            subtitleKey: "Open another local project folder in the current window.",
            keys: "⌘O",
            keywords: "open folder project 打开文件夹"),
        KeyboardShortcutEntry(
            id: "toggle-sidebar",
            category: .viewAndWindow,
            titleKey: "Toggle Sidebar",
            subtitleKey: "Show or hide the project sidebar.",
            keys: "⌘B",
            keywords: "sidebar files toggle 侧边栏 收起 展开"),
        KeyboardShortcutEntry(
            id: "sidebar-files",
            category: .viewAndWindow,
            titleKey: "Files",
            subtitleKey: "Switch the sidebar to the project file tree.",
            keys: "⌘1",
            keywords: "files tree sidebar 文件 目录树"),
        KeyboardShortcutEntry(
            id: "sidebar-changes",
            category: .viewAndWindow,
            titleKey: "Changes",
            subtitleKey: "Switch the sidebar to Git changes review.",
            keys: "⌘2",
            keywords: "changes git diff sidebar 变更 审阅"),
        KeyboardShortcutEntry(
            id: "sidebar-search",
            category: .viewAndWindow,
            titleKey: "Search",
            subtitleKey: "Switch the sidebar to project-wide search.",
            keys: "⌘3",
            keywords: "search sidebar 搜索"),
        KeyboardShortcutEntry(
            id: "markdown-preview",
            category: .viewAndWindow,
            titleKey: "Markdown preview",
            subtitleKey: "Toggle native split Markdown and Mermaid preview.",
            keys: "⇧⌘V",
            keywords: "markdown preview mermaid 预览"),
        KeyboardShortcutEntry(
            id: "soft-wrap",
            category: .viewAndWindow,
            titleKey: "Soft Wrap",
            subtitleKey: "Toggle TextKit 2 word wrapping for long lines.",
            keys: "⌥Z",
            keywords: "soft wrap word wrap 自动换行"),
        KeyboardShortcutEntry(
            id: "zoom-in",
            category: .viewAndWindow,
            titleKey: "Zoom In",
            subtitleKey: "Increase editor font size.",
            keys: "⌘+",
            keywords: "zoom in font size 放大"),
        KeyboardShortcutEntry(
            id: "zoom-out",
            category: .viewAndWindow,
            titleKey: "Zoom Out",
            subtitleKey: "Decrease editor font size.",
            keys: "⌘-",
            keywords: "zoom out font size 缩小"),
        KeyboardShortcutEntry(
            id: "actual-size",
            category: .viewAndWindow,
            titleKey: "Actual Size",
            subtitleKey: "Reset editor font size back to 100%.",
            keys: "⌘0",
            keywords: "actual size reset zoom 重置缩放"),
        KeyboardShortcutEntry(
            id: "open-settings",
            category: .viewAndWindow,
            titleKey: "Settings…",
            subtitleKey: "Open Loffo appearance, reading, external tools, and shortcuts.",
            keys: "⌘,",
            keywords: "settings preferences 设置 偏好"),
    ]
}
