import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct ProjectSearchSidebar: View {
    @ObservedObject var model: WorkspaceModel
    @ObservedObject var session: ProjectSearchSession
    let focusTrigger: UUID
    let onOpenMatch: (String, Int, String) -> Void

    @FocusState private var queryFocused: Bool
    @State private var collapsedFiles: Set<String> = []
    @State private var hoveredMatchID: String?
    @State private var selectedMatchID: String?

    private struct VisibleMatchItem: Identifiable {
        let id: String
        let path: String
        let line: Int
    }

    private var visibleMatches: [VisibleMatchItem] {
        guard let results = session.results else { return [] }
        var items: [VisibleMatchItem] = []
        for file in results.files where !collapsedFiles.contains(file.path) {
            for match in file.matches {
                items.append(
                    VisibleMatchItem(id: "\(file.path)#\(match.id)", path: file.path, line: match.line))
            }
        }
        return items
    }

    private var triggerToken: SearchTrigger {
        SearchTrigger(
            query: session.currentQuery,
            root: model.root,
            filesRevision: model.fileTreeRevision)
    }

    private struct SearchTrigger: Equatable {
        let query: ProjectSearchQuery
        let root: URL?
        let filesRevision: UUID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchHeader
            LoffoPalette.border.opacity(0.85).frame(height: 0.5)
            searchInputBox
            statusSummary
            resultsList
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LoffoPalette.sidebarSurface)
        .task(id: triggerToken) {
            session.scheduleSearch(
                in: model.root,
                paths: model.files.map(\.path),
                expectedRootIdentity: model.rootIdentity)
        }
        .onChange(of: focusTrigger, initial: true) {
            Task { @MainActor in
                await Task.yield()
                queryFocused = true
            }
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 3) {
            Text(L10n.text("Search"))
                .font(LoffoTypography.section)
                .foregroundStyle(LoffoPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            optionButton("Aa", isOn: session.isCaseSensitive, label: L10n.text("Match case")) {
                session.isCaseSensitive.toggle()
            }
            optionButton("ab", isOn: session.isWholeWord, label: L10n.text("Match whole word")) {
                session.isWholeWord.toggle()
            }
            optionButton(".*", isOn: session.isRegex, label: L10n.text("Use regular expression")) {
                session.isRegex.toggle()
            }
            LoffoIconButton(
                systemImage: "line.3.horizontal.decrease",
                label: L10n.text("Filter by file path"),
                isActive: session.showsPathFilter,
                size: 22,
                iconSize: 11
            ) {
                session.showsPathFilter.toggle()
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: LoffoMetrics.reviewColumnHeader)
    }

    private var searchInputBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary)
                TextField(L10n.text("Search in project"), text: $session.query)
                    .font(LoffoTypography.listRow)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .onKeyPress(.downArrow) {
                        stepSelectedMatch(1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        stepSelectedMatch(-1)
                        return .handled
                    }
                    .onSubmit {
                        if let selectedMatchID,
                            let chosen = visibleMatches.first(where: { $0.id == selectedMatchID })
                        {
                            onOpenMatch(chosen.path, chosen.line, session.query)
                        } else {
                            session.scheduleSearch(
                                in: model.root, paths: model.files.map(\.path),
                                expectedRootIdentity: model.rootIdentity, immediate: true)
                        }
                    }
                    .accessibilityLabel(L10n.text("Search in project"))

                if !session.query.isEmpty {
                    Button {
                        session.clear()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(LoffoPalette.secondary)
                    }
                    .buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .help(L10n.text("Clear search"))
                    .accessibilityLabel(L10n.text("Clear search"))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.75)
            }

            if session.showsPathFilter {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(LoffoPalette.secondary)
                    TextField(
                        L10n.text("Files to include (e.g. *.swift, Sources/)"), text: $session.pathFilter
                    )
                    .font(LoffoTypography.metadata)
                    .textFieldStyle(.plain)
                    .accessibilityLabel(L10n.text("Files to include"))
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.75)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    @ViewBuilder private var statusSummary: some View {
        if session.isSearching {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.text("Searching…"))
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        } else if let error = session.error {
            Text(error)
                .font(LoffoTypography.metadata)
                .foregroundStyle(LoffoPalette.removed)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        } else if let results = session.results, !session.query.isEmpty {
            let summaryText: String = {
                if results.totalMatches == 0 {
                    return L10n.text("No results found")
                }
                if results.isLimited {
                    return L10n.format(
                        "%ld+ results in %ld files", results.totalMatches, results.files.count)
                }
                return L10n.format(
                    "%ld results in %ld files", results.totalMatches, results.files.count)
            }()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: summaryText)
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary)
                if results.isLimited {
                    Text(L10n.text("Result limit reached. Refine your query or path filter."))
                        .font(.system(size: 10))
                        .foregroundStyle(LoffoPalette.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder private var resultsList: some View {
        if session.query.isEmpty && !session.isSearching {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("Find text or regex across tracked project files."))
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollViewReader { proxy in
                LoffoScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if let results = session.results {
                            ForEach(results.files) { file in
                                let collapsed = collapsedFiles.contains(file.path)
                                fileHeader(file, collapsed: collapsed)
                                if !collapsed {
                                    ForEach(file.matches) { match in
                                        let rowID = "\(file.path)#\(match.id)"
                                        matchRow(path: file.path, match: match, rowID: rowID)
                                            .id(rowID)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .onChange(of: selectedMatchID) { _, next in
                    if let next { proxy.scrollTo(next) }
                }
                .onChange(of: session.query) {
                    selectedMatchID = nil
                }
            }
        }
    }

    private func fileHeader(_ file: ProjectSearchFileResult, collapsed: Bool) -> some View {
        Button {
            if collapsed {
                collapsedFiles.remove(file.path)
            } else {
                collapsedFiles.insert(file.path)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(LoffoPalette.secondary)
                    .frame(width: 10)
                Image(systemName: "doc")
                    .font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary)
                Text(verbatim: (file.path as NSString).lastPathComponent)
                    .font(LoffoTypography.listEmphasis)
                    .foregroundStyle(LoffoPalette.text)
                    .lineLimit(1)
                let parent = (file.path as NSString).deletingLastPathComponent
                if !parent.isEmpty {
                    Text(verbatim: parent)
                        .font(.system(size: 10))
                        .foregroundStyle(LoffoPalette.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Text(verbatim: file.hasMoreInFile ? "\(file.matches.count)+" : "\(file.matches.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(LoffoPalette.toolbarControlFill, in: Capsule())
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .help(file.path)
    }

    private func stepSelectedMatch(_ delta: Int) {
        let list = visibleMatches
        guard !list.isEmpty else { return }
        if let selectedMatchID, let idx = list.firstIndex(where: { $0.id == selectedMatchID }) {
            let next = (idx + delta + list.count) % list.count
            self.selectedMatchID = list[next].id
        } else {
            selectedMatchID = delta >= 0 ? list.first?.id : list.last?.id
        }
    }

    private func matchRowBackground(selected: Bool, hovered: Bool) -> Color {
        if selected { return LoffoPalette.neutralSelection }
        if hovered { return LoffoPalette.hoverSurface }
        return .clear
    }

    private func matchRow(path: String, match: ProjectSearchMatch, rowID: String) -> some View {
        let isSelected = selectedMatchID == rowID
        let isHovered = hoveredMatchID == rowID
        return Button {
            selectedMatchID = rowID
            onOpenMatch(path, match.line, session.query)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "\(match.line)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .frame(width: 34, alignment: .trailing)
                highlightedPreview(match.preview, range: match.matchRange)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(matchRowBackground(selected: isSelected, hovered: isHovered))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .onHover { hovering in
            if hovering {
                hoveredMatchID = rowID
            } else if hoveredMatchID == rowID {
                hoveredMatchID = nil
            }
        }
        .help("\(path):\(match.line)")
    }

    private func highlightedPreview(_ text: String, range: NSRange) -> Text {
        let ns = text as NSString
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= ns.length else {
            return Text(verbatim: text).foregroundStyle(LoffoPalette.text)
        }
        let prefix = ns.substring(to: range.location)
        let hit = ns.substring(with: range)
        let suffix = ns.substring(from: NSMaxRange(range))
        var attributed = AttributedString(prefix)
        attributed.foregroundColor = LoffoPalette.secondary
        var hitAttr = AttributedString(hit)
        hitAttr.foregroundColor = LoffoPalette.text
        hitAttr.backgroundColor = LoffoPalette.findMatchBackground
        var tailAttr = AttributedString(suffix)
        tailAttr.foregroundColor = LoffoPalette.secondary
        return Text(attributed + hitAttr + tailAttr)
    }

    private func optionButton(
        _ symbol: String, isOn: Bool, label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: symbol)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(isOn ? LoffoPalette.accent : LoffoPalette.secondary)
                .frame(width: 21, height: 19)
                .background(
                    isOn ? LoffoPalette.accentSubtle : .clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : [.isToggle])
    }
}
