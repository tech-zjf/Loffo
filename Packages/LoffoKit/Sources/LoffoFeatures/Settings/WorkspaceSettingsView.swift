import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

/// Full-window immersive settings view (left navigation rail + spacious centered detail canvas).
/// Keeps global preferences, themes, reading defaults, external tool selection, and a searchable
/// keyboard shortcut index cleanly organized outside the main reading chrome.
struct WorkspaceSettingsView: View {
    @Binding var selectedSection: WorkspaceSettingsSection
    let appearance: AppearancePreference
    let language: AppLanguagePreference
    @Binding var softWrap: Bool
    @Binding var editorFontSize: Double
    @Binding var usesSideBySideDiff: Bool
    @Binding var ignoresWhitespace: Bool
    @Binding var expandsContext: Bool
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var editorThemes: EditorThemeSettings
    @ObservedObject var recentProjects: RecentProjectsStore
    let onSelectAppearance: (AppearancePreference) -> Void
    let onSelectLanguage: (AppLanguagePreference) -> Void
    let onImportTheme: () -> Void
    let onClose: () -> Void

    @AppStorage(ExternalAppLauncher.preferredTerminalDefaultsKey) private var preferredTerminalID = ""
    @AppStorage(ExternalAppLauncher.preferredEditorDefaultsKey) private var preferredEditorID = ""
    @State private var shortcutQuery = ""
    @State private var shortcutCategory: ShortcutCategory?
    @State private var hoveredNav: WorkspaceSettingsSection?
    @State private var backHovered = false
    @State private var detectedTerminals: [InstalledExternalTerminal] = []
    @State private var detectedEditors: [InstalledExternalEditor] = []
    @State private var cachedAppIcons: [String: NSImage] = [:]
    @StateObject private var cliCopyFeedback = CopyPathFeedback(duration: .seconds(1.4))

    var body: some View {
        HStack(spacing: 0) {
            settingsSidebar
            Rectangle().fill(LoffoPalette.border.opacity(0.8)).frame(width: 0.5)
            detailCanvas
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LoffoPalette.canvas)
        .background(LoffoCursorShield())
        .loffoCursor(.arrow)
        .onAppear {
            refreshExternalTools()
        }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
    }

    // MARK: - Left Sidebar

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: LoffoMetrics.railTopInset + 4)

            Button(action: onClose) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L10n.text("Back to App"))
                        .font(LoffoTypography.control)
                }
                .foregroundStyle(LoffoPalette.text)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    backHovered ? LoffoPalette.sidebarKeyboardFocus : .clear,
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .onHover { backHovered = $0 }
            .loffoCursor(.pointingHand)
            .padding(.horizontal, 12)
            .padding(.bottom, 16)

            Text(L10n.text("Application"))
                .font(LoffoTypography.section)
                .foregroundStyle(LoffoPalette.secondary)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)

            VStack(spacing: 2) {
                ForEach(WorkspaceSettingsSection.allCases) { section in
                    navRow(section)
                }
            }
            .padding(.horizontal, 12)

            Spacer()

            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                Text(verbatim: "v\(version)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary.opacity(0.55))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
            }
        }
        .frame(width: 224)
        .frame(maxHeight: .infinity)
        .background(LoffoPalette.navigationSurface)
    }

    private func navRow(_ section: WorkspaceSettingsSection) -> some View {
        let selected = selectedSection == section
        let hovered = hoveredNav == section
        let rowBg: Color =
            if selected {
                LoffoPalette.neutralSelection
            } else if hovered {
                LoffoPalette.hoverSurface
            } else {
                .clear
            }
        return Button {
            selectedSection = section
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.icon)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundStyle(selected ? LoffoPalette.accent : LoffoPalette.secondary)
                    .frame(width: 18)
                Text(L10n.text(section.titleKey))
                    .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                    .foregroundStyle(LoffoPalette.text)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(rowBg, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .onHover { inside in
            if inside {
                hoveredNav = section
            } else if hoveredNav == section {
                hoveredNav = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Right Detail Canvas

    private var detailCanvas: some View {
        LoffoScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch selectedSection {
                case .general:
                    generalSection
                case .appearance:
                    appearanceSection
                case .reading:
                    readingSection
                case .externalTools:
                    externalToolsSection
                case .shortcuts:
                    shortcutsSection
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 44)
            .padding(.top, 42)
            .padding(.bottom, 56)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LoffoPalette.canvas)
    }

    // MARK: - Section 1: General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: L10n.text("General"),
                subtitle: L10n.text("Language, recent projects, and command-line launcher."))

            settingRow(
                title: L10n.text("Language"),
                subtitle: L10n.text("Choose the display language for Loffo menus and panels.")
            ) {
                LoffoSelectMenu(
                    L10n.text("Language"),
                    selectedID: language.rawValue,
                    choices: [
                        .init(AppLanguagePreference.system.rawValue, L10n.text("System")),
                        .init(AppLanguagePreference.english.rawValue, L10n.text("English")),
                        .init(
                            AppLanguagePreference.simplifiedChinese.rawValue,
                            L10n.text("Simplified Chinese")),
                    ],
                    width: 176
                ) { chosen in
                    if let pref = AppLanguagePreference(rawValue: chosen) {
                        onSelectLanguage(pref)
                    }
                }
            }

            sectionDivider

            settingRow(
                title: L10n.text("Recent Projects"),
                subtitle: L10n.format(
                    "%ld projects saved locally for quick reopening.",
                    recentProjects.entries.count)
            ) {
                LoffoActionButton(L10n.text("Clear All"), tone: .secondary) {
                    recentProjects.clear()
                }
                .disabled(recentProjects.entries.isEmpty)
            }

            sectionDivider

            let cliInstalled = isCLIInstalled
            settingRow(
                title: L10n.text("Command Line Tool"),
                subtitle: cliInstalled
                    ? L10n.text("Installed at ~/.local/bin/loffo. Launch from any terminal.")
                    : L10n.text("Launch Loffo directly from Terminal with file and line targets.")
            ) {
                LoffoActionButton(
                    cliCopyFeedback.isCopied
                        ? L10n.text("Copied")
                        : L10n.text(cliInstalled ? "Copy Usage" : "Copy Install Command"),
                    icon: cliCopyFeedback.isCopied ? "checkmark" : "doc.on.doc",
                    tone: .secondary
                ) {
                    let snippet =
                        cliInstalled
                        ? "loffo path/to/file.swift:42 --diff"
                        : "curl -fsSL https://raw.githubusercontent.com/tech-zjf/Loffo/main/scripts/install.sh | sh"
                    cliCopyFeedback.copy(snippet) { value in
                        NSPasteboard.general.clearContents()
                        return NSPasteboard.general.setString(value, forType: .string)
                    }
                }
            }
        }
    }

    private var isCLIInstalled: Bool {
        let candidates = [
            NSHomeDirectory() + "/.local/bin/loffo",
            "/usr/local/bin/loffo",
            "/opt/homebrew/bin/loffo",
        ]
        return candidates.contains { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: - Section 2: Appearance & Themes

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: L10n.text("Appearance & Themes"),
                subtitle: L10n.text("Switch between light and dark appearance or import a syntax theme."))

            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("Appearance"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LoffoPalette.text)

                HStack(spacing: 14) {
                    appearanceCard(.system, title: L10n.text("System"))
                    appearanceCard(.light, title: L10n.text("Light"))
                    appearanceCard(.dark, title: L10n.text("Dark"))
                }
            }
            .padding(.vertical, 16)

            sectionDivider

            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("Syntax Theme"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(LoffoPalette.text)
                        Text(
                            L10n.text(
                                "Import any VS Code or Zed JSON syntax theme. Contrast is checked automatically."
                            )
                        )
                        .font(LoffoTypography.metadata)
                        .foregroundStyle(LoffoPalette.secondary)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        LoffoActionButton(L10n.text("Use Default Syntax Theme"), tone: .secondary) {
                            editorThemes.reset()
                        }
                        .disabled(editorThemes.theme == .standard)

                        LoffoActionButton(L10n.text("Import Editor Theme…"), tone: .primary) {
                            onImportTheme()
                        }
                    }
                }

                syntaxThemeSwatches
            }
            .padding(.vertical, 16)
        }
    }

    private func appearanceCard(_ target: AppearancePreference, title: String) -> some View {
        let selected = appearance == target
        return Button {
            onSelectAppearance(target)
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    switch target {
                    case .light:
                        miniWindowMockup(isDark: false)
                    case .dark:
                        miniWindowMockup(isDark: true)
                    case .system:
                        GeometryReader { geo in
                            ZStack {
                                miniWindowMockup(isDark: false)
                                miniWindowMockup(isDark: true)
                                    .mask(
                                        HStack(spacing: 0) {
                                            Spacer().frame(width: geo.size.width / 2)
                                            Rectangle()
                                        })
                            }
                        }
                    }
                }
                .frame(height: 82)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            selected ? LoffoPalette.accent : LoffoPalette.border,
                            lineWidth: selected ? 2 : 0.75)
                }

                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? LoffoPalette.text : LoffoPalette.secondary)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(LoffoPalette.accent)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func miniWindowMockup(isDark: Bool) -> some View {
        let bg =
            isDark ? Color(red: 0.11, green: 0.115, blue: 0.13) : Color(red: 0.985, green: 0.985, blue: 0.99)
        let sidebar =
            isDark ? Color(red: 0.145, green: 0.15, blue: 0.17) : Color(red: 0.945, green: 0.95, blue: 0.96)
        let lineStrong = isDark ? Color.white.opacity(0.28) : Color.black.opacity(0.22)
        let lineSoft = isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    Circle().fill(Color.red.opacity(0.7)).frame(width: 5, height: 5)
                    Circle().fill(Color.yellow.opacity(0.7)).frame(width: 5, height: 5)
                    Circle().fill(Color.green.opacity(0.7)).frame(width: 5, height: 5)
                }
                .padding(.bottom, 4)
                RoundedRectangle(cornerRadius: 2).fill(LoffoPalette.accent.opacity(0.75)).frame(
                    width: 28, height: 4)
                RoundedRectangle(cornerRadius: 2).fill(lineSoft).frame(width: 34, height: 4)
                RoundedRectangle(cornerRadius: 2).fill(lineSoft).frame(width: 22, height: 4)
                Spacer()
            }
            .padding(8)
            .frame(width: 56)
            .background(sidebar)

            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(lineStrong).frame(width: 66, height: 4)
                RoundedRectangle(cornerRadius: 2).fill(LoffoPalette.accent.opacity(0.65)).frame(
                    width: 48, height: 4)
                RoundedRectangle(cornerRadius: 2).fill(LoffoPalette.added.opacity(0.55)).frame(
                    width: 78, height: 4)
                RoundedRectangle(cornerRadius: 2).fill(lineSoft).frame(width: 58, height: 4)
                Spacer()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(bg)
        }
    }

    private var syntaxThemeSwatches: some View {
        let theme = editorThemes.theme
        let swatches: [(String, Color)] = [
            ("Keyword", theme.color(for: .keyword)),
            ("Type", theme.color(for: .type)),
            ("Function", theme.color(for: .functionCall)),
            ("String", theme.color(for: .string)),
            ("Number", theme.color(for: .number)),
            ("Comment", theme.color(for: .comment)),
        ]
        return HStack(spacing: 10) {
            ForEach(swatches, id: \.0) { label, color in
                HStack(spacing: 6) {
                    Circle()
                        .fill(color)
                        .frame(width: 9, height: 9)
                    Text(verbatim: label)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LoffoPalette.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(LoffoPalette.sidebarSurface, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(LoffoPalette.border.opacity(0.65), lineWidth: 0.6)
                }
            }
        }
    }

    // MARK: - Section 3: Reading & Diff

    private var readingSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: L10n.text("Reading & Diff"),
                subtitle: L10n.text("Typography, line wrapping, and default diff review behavior."))

            settingRow(
                title: L10n.text("Editor Font Size"),
                subtitle: L10n.text("Adjust code reading size across all windows (⌘+ / ⌘- / ⌘0).")
            ) {
                HStack(spacing: 6) {
                    LoffoActionButton("", icon: "minus", tone: .secondary, compact: true) {
                        editorFontSize = max(Double(LoffoMetrics.minimumCodeSize), editorFontSize - 1)
                    }
                    .disabled(editorFontSize <= Double(LoffoMetrics.minimumCodeSize))

                    Text(verbatim: "\(Int(editorFontSize.rounded())) pt")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .frame(width: 42)

                    LoffoActionButton("", icon: "plus", tone: .secondary, compact: true) {
                        editorFontSize = min(Double(LoffoMetrics.maximumCodeSize), editorFontSize + 1)
                    }
                    .disabled(editorFontSize >= Double(LoffoMetrics.maximumCodeSize))

                    if abs(editorFontSize - Double(LoffoMetrics.codeSize)) >= 0.5 {
                        LoffoActionButton(L10n.text("Reset"), tone: .secondary, compact: true) {
                            editorFontSize = Double(LoffoMetrics.codeSize)
                        }
                    }
                }
            }

            liveCodePreviewCard
                .padding(.bottom, 16)

            sectionDivider

            settingRow(
                title: L10n.text("Soft Wrap"),
                subtitle: L10n.text(
                    "Wrap long lines to fit the viewport. Automatically paused in split diff or very large files."
                )
            ) {
                LoffoToggleSwitch(L10n.text("Soft Wrap"), isOn: $softWrap)
            }

            sectionDivider

            settingRow(
                title: L10n.text("Default Diff Layout"),
                subtitle: L10n.text("Choose between single-column unified diffs or side-by-side splits.")
            ) {
                LoffoSegmentedControl(
                    selection: $usesSideBySideDiff,
                    options: [
                        .init(false, title: L10n.text("Unified diff")),
                        .init(true, title: L10n.text("Side-by-side diff")),
                    ]
                )
                .frame(width: 230)
            }

            sectionDivider

            settingRow(
                title: L10n.text("Ignore Whitespace"),
                subtitle: L10n.text("Hide indentation and spacing-only edits when reviewing diffs.")
            ) {
                LoffoToggleSwitch(L10n.text("Ignore Whitespace"), isOn: $ignoresWhitespace)
            }

            sectionDivider

            settingRow(
                title: L10n.text("Show Full File"),
                subtitle: L10n.text("Expand all unchanged context lines in unified diffs by default.")
            ) {
                LoffoToggleSwitch(L10n.text("Show Full File"), isOn: $expandsContext)
            }
        }
    }

    private var liveCodePreviewCard: some View {
        let theme = editorThemes.theme
        let size = CGFloat(editorFontSize)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(verbatim: "func ")
                    .foregroundStyle(theme.color(for: .keyword))
                Text(verbatim: "reviewCheckpoint")
                    .foregroundStyle(theme.color(for: .functionCall))
                Text(verbatim: "(in root: ")
                    .foregroundStyle(LoffoPalette.text)
                Text(verbatim: "URL")
                    .foregroundStyle(theme.color(for: .type))
                Text(verbatim: ") -> ")
                    .foregroundStyle(LoffoPalette.text)
                Text(verbatim: "Bool")
                    .foregroundStyle(theme.color(for: .type))
                Text(verbatim: " {")
                    .foregroundStyle(LoffoPalette.text)
            }
            HStack(spacing: 0) {
                Text(verbatim: "    // Local, read-only, zero repo writes")
                    .foregroundStyle(theme.color(for: .comment))
            }
            HStack(spacing: 0) {
                Text(verbatim: "    return ")
                    .foregroundStyle(theme.color(for: .keyword))
                Text(verbatim: "\"ready\"")
                    .foregroundStyle(theme.color(for: .string))
                Text(verbatim: ".count == ")
                    .foregroundStyle(LoffoPalette.text)
                Text(verbatim: "5")
                    .foregroundStyle(theme.color(for: .number))
            }
            Text(verbatim: "}")
                .foregroundStyle(LoffoPalette.text)
        }
        .font(.system(size: size, design: .monospaced))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LoffoPalette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(LoffoPalette.border.opacity(0.75), lineWidth: 0.75)
        }
    }

    // MARK: - Section 4: External Tools

    private var externalToolsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                sectionHeader(
                    title: L10n.text("External Tools"),
                    subtitle: L10n.text(
                        "Choose which terminal and editor Loffo hands off to when you need to edit or run commands."
                    ))
                Spacer(minLength: 16)
                LoffoActionButton(L10n.text("Refresh"), icon: "arrow.clockwise", tone: .secondary) {
                    ExternalAppLauncher.invalidateCache()
                    refreshExternalTools()
                }
                .padding(.top, 2)
            }

            let terminalChoices: [LoffoSelectMenu.Choice] =
                [.init("", L10n.text("Automatic"))]
                + detectedTerminals.map { .init($0.id, $0.kind.displayName) }
            settingRow(
                title: L10n.text("Preferred Terminal"),
                subtitle: L10n.text(
                    "Used by “Open in Terminal” in the toolbar, Worktrees, and Command Palette.")
            ) {
                LoffoSelectMenu(
                    L10n.text("Preferred Terminal"),
                    selectedID: preferredTerminalID,
                    choices: terminalChoices,
                    width: 184
                ) { preferredTerminalID = $0 }
            }

            sectionDivider

            let editorChoices: [LoffoSelectMenu.Choice] =
                [.init("", L10n.text("Automatic"))]
                + detectedEditors.map { .init($0.id, $0.kind.displayName) }
            settingRow(
                title: L10n.text("Preferred Editor"),
                subtitle: L10n.text("Primary editor shown in file actions when handing off to make edits.")
            ) {
                LoffoSelectMenu(
                    L10n.text("Preferred Editor"),
                    selectedID: preferredEditorID,
                    choices: editorChoices,
                    width: 184
                ) { preferredEditorID = $0 }
            }

            if !detectedEditors.isEmpty || !detectedTerminals.isEmpty {
                sectionDivider

                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.text("Detected on this Mac"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LoffoPalette.secondary)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 140), spacing: 8)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(detectedEditors) { editor in
                            detectedAppChip(name: editor.kind.displayName, appURL: editor.appURL)
                        }
                        ForEach(detectedTerminals) { term in
                            detectedAppChip(name: term.kind.displayName, appURL: term.appURL)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
        }
    }

    private func detectedAppChip(name: String, appURL: URL) -> some View {
        let icon = cachedAppIcons[appURL.path]
        return HStack(spacing: 7) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "app")
                    .font(.system(size: 13))
                    .foregroundStyle(LoffoPalette.secondary)
                    .frame(width: 16, height: 16)
            }
            Text(verbatim: name)
                .font(LoffoTypography.metadata)
                .foregroundStyle(LoffoPalette.text)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(LoffoPalette.sidebarSurface, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(LoffoPalette.border.opacity(0.6), lineWidth: 0.6)
        }
    }

    // MARK: - Section 5: Keyboard Shortcuts

    private var filteredShortcuts: [KeyboardShortcutEntry] {
        let trimmed = shortcutQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return KeyboardShortcutCatalog.all.filter { entry in
            if let shortcutCategory, entry.category != shortcutCategory {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            let localizedTitle = L10n.text(entry.titleKey).lowercased()
            let localizedSub = L10n.text(entry.subtitleKey).lowercased()
            return localizedTitle.contains(trimmed)
                || localizedSub.contains(trimmed)
                || entry.keys.lowercased().contains(trimmed)
                || entry.keywords.lowercased().contains(trimmed)
        }
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                title: L10n.text("Keyboard Shortcuts"),
                subtitle: L10n.text("Browse every shortcut across navigation, diff review, and AI workflows.")
            )

            // Search box matching calm macOS / Codex reference aesthetic
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(LoffoPalette.secondary)
                TextField(L10n.text("Search shortcuts…"), text: $shortcutQuery)
                    .font(LoffoTypography.listRow)
                    .textFieldStyle(.plain)
                if !shortcutQuery.isEmpty {
                    Button {
                        shortcutQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(LoffoPalette.sidebarSurface, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(LoffoPalette.border.opacity(0.75), lineWidth: 0.75)
            }
            .padding(.bottom, 12)

            // Category filter pills
            HStack(spacing: 6) {
                shortcutCategoryPill(title: L10n.text("All"), selected: shortcutCategory == nil) {
                    shortcutCategory = nil
                }
                ForEach(ShortcutCategory.allCases) { category in
                    shortcutCategoryPill(
                        title: L10n.text(category.titleKey),
                        selected: shortcutCategory == category
                    ) {
                        shortcutCategory = (shortcutCategory == category) ? nil : category
                    }
                }
            }
            .padding(.bottom, 22)

            let matches = filteredShortcuts
            if matches.isEmpty {
                Text(L10n.text("No matching shortcuts"))
                    .font(LoffoTypography.listRow)
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.vertical, 24)
            } else {
                let activeCategories = ShortcutCategory.allCases.filter { cat in
                    matches.contains { $0.category == cat }
                }
                ForEach(activeCategories) { category in
                    let items = matches.filter { $0.category == category }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L10n.text(category.titleKey))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(LoffoPalette.secondary)
                            .padding(.top, 8)
                            .padding(.bottom, 8)

                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { sectionDivider }
                            HStack(spacing: 16) {
                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(L10n.text(item.titleKey))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(LoffoPalette.text)
                                    Text(L10n.text(item.subtitleKey))
                                        .font(LoffoTypography.metadata)
                                        .foregroundStyle(LoffoPalette.secondary)
                                }
                                Spacer(minLength: 16)
                                LoffoKeycapBadge(item.keys)
                            }
                            .padding(.vertical, 11)
                        }
                    }
                    .padding(.bottom, 18)
                }
            }
        }
    }

    private func shortcutCategoryPill(
        title: String, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? LoffoPalette.canvas : LoffoPalette.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    selected ? LoffoPalette.text : LoffoPalette.sidebarSurface,
                    in: Capsule()
                )
                .overlay {
                    if !selected {
                        Capsule().strokeBorder(LoffoPalette.border.opacity(0.65), lineWidth: 0.6)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
    }

    // MARK: - Shared Layout Primitives

    private func sectionHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(LoffoPalette.text)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(LoffoPalette.secondary)
        }
        .padding(.bottom, 22)
    }

    private func settingRow<Control: View>(
        title: String, subtitle: String, @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LoffoPalette.text)
                Text(subtitle)
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary)
            }
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 14)
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(LoffoPalette.border.opacity(0.65))
            .frame(height: 0.5)
    }

    private func refreshExternalTools() {
        let terminals = ExternalAppLauncher.installedTerminals()
        let editors = ExternalAppLauncher.installedEditors()
        detectedTerminals = terminals
        detectedEditors = editors
        var icons: [String: NSImage] = [:]
        for item in editors {
            icons[item.appURL.path] = NSWorkspace.shared.icon(forFile: item.appURL.path)
        }
        for item in terminals {
            icons[item.appURL.path] = NSWorkspace.shared.icon(forFile: item.appURL.path)
        }
        cachedAppIcons = icons
    }
}
