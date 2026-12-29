import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct GitLogPanel: View {
    @ObservedObject var model: WorkspaceModel

    @State private var returningTo: String?
    @State private var isFinding = false
    @State private var findQuery = ""
    @State private var highlighted: String?
    @FocusState private var focusedCommit: String?
    @State private var comparisonBase: FileCommit?

    var body: some View {
        GeometryReader { geometry in
            let graphWidth = max(48, CGFloat(model.graphLayout.width) * 12 + 12)
            let minimumTableWidth = graphWidth + 444
            let scrollerWidth = NSScroller.scrollerWidth(for: .mini, scrollerStyle: .legacy)
            let needsHorizontalScroll = geometry.size.width - scrollerWidth < minimumTableWidth
            let visibleReferences =
                model.repositoryHistoryFilter.showsRemoteBranches
                ? model.repositoryReferences
                : model.repositoryReferences.filter { $0.kind != .remoteBranch }
            let referencesByCommit = Dictionary(grouping: visibleReferences, by: \.targetCommit)
                .mapValues {
                    Self.prioritizedReferences($0, headReference: model.repositoryHistoryHeadReference)
                }
            if let selected = model.inspectedGraphCommit {
                CommitInspectionPanel(model: model, commit: selected) {
                    returningTo = selected.id
                    model.inspectedGraphCommit = nil
                }.id(
                    selected.id)
            } else {
                VStack(spacing: 0) {
                    branchControls(width: geometry.size.width)
                    LoffoPalette.border.frame(height: 0.5)
                    if let base = comparisonBase {
                        CommitComparisonBanner(base: base) { comparisonBase = nil }
                    }
                    ScrollViewReader { proxy in
                        if isFinding {
                            GitGraphFindBar(
                                model: model, query: $findQuery, highlighted: highlighted,
                                reveal: { id in
                                    highlighted = id
                                    if let id { proxy.scrollTo(id, anchor: .center) }
                                }, close: closeFind)
                        }
                        LoffoScrollView(axes: needsHorizontalScroll ? [.vertical, .horizontal] : .vertical) {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                Section {
                                    if model.repositoryHistoryFilter.referenceName == nil,
                                        model.repositoryHistoryFilter.direction == nil,
                                        !model.changedFiles.isEmpty
                                    {
                                        Button {
                                            if let path = model.selected.flatMap({
                                                model.repositoryChangesSession.file(atPath: $0)?.path
                                            })
                                                ?? model.changedFiles.first?.path
                                            {
                                                model.openEditor(
                                                    EditorDestination(path: path, kind: .changes),
                                                    toSide: model.hasSideGroup && !model.graphOnSide)
                                            }
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: "circle.dashed").frame(
                                                    width: graphWidth, alignment: .leading)
                                                Text(
                                                    L10n.format(
                                                        "Uncommitted changes (%ld)", model.changedFiles.count)
                                                )
                                            }.frame(maxWidth: .infinity, alignment: .leading).padding(
                                                .horizontal, 10
                                            )
                                            .frame(height: 26).contentShape(Rectangle())
                                        }.buttonStyle(.plain).loffoCursor(.pointingHand)
                                    }
                                    ForEach(model.repositoryHistory) { commit in
                                        let references = referencesByCommit[commit.id] ?? []
                                        let lane = model.graphLayout.rows[commit.id]?.lane ?? 0
                                        Button {
                                            inspect(commit)
                                        } label: {
                                            HStack(spacing: 8) {
                                                if let row = model.graphLayout.rows[commit.id] {
                                                    GraphCell(
                                                        row: row,
                                                        isHead: commit.id == model.repositoryHistoryHead
                                                    ).frame(width: graphWidth)
                                                }
                                                if commit.id == model.repositoryHistoryHead {
                                                    GitReferenceBadge(
                                                        title: "HEAD", color: GraphCell.color(lane),
                                                        icon: "circle",
                                                        isCurrent: true)
                                                }
                                                ForEach(references.prefix(3)) { reference in
                                                    GitReferenceBadge(
                                                        title: reference.shortName,
                                                        color: GraphCell.color(lane),
                                                        icon: reference.kind == .tag
                                                            ? "tag"
                                                            : (reference.kind == .remoteBranch
                                                                ? "cloud" : "arrow.triangle.branch"),
                                                        isCurrent: reference.matches(
                                                            model.repositoryHistoryHeadReference)
                                                    )
                                                    .help(reference.name)
                                                }
                                                if references.count > 3 {
                                                    GitReferenceBadge(
                                                        title: "+\(references.count - 3)",
                                                        color: GraphCell.color(lane), icon: nil
                                                    )
                                                    .help(
                                                        references.dropFirst(3).map(\.name).joined(
                                                            separator: "\n"))
                                                }
                                                if let direction = model.repositoryHistoryFilter.direction
                                                    ?? model.graphLayout.rows[commit.id]?.direction
                                                {
                                                    let incoming = direction == .incoming
                                                    Image(
                                                        systemName: incoming
                                                            ? "arrow.down.circle" : "arrow.up.circle"
                                                    )
                                                    .foregroundStyle(incoming ? Color.teal : Color.indigo)
                                                    .accessibilityLabel(
                                                        L10n.text(incoming ? "Incoming" : "Outgoing")
                                                    )
                                                    .help(L10n.text(incoming ? "Incoming" : "Outgoing"))
                                                }
                                                Text(commit.subject).lineLimit(1).help(commit.subject)
                                                    .font(LoffoTypography.listRow)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                Text(
                                                    commit.committedAt?.formatted(
                                                        date: .abbreviated, time: .shortened)
                                                        ?? ""
                                                )
                                                .monospacedDigit().lineLimit(1)
                                                .frame(width: 149, alignment: .leading)
                                                Text(commit.author).lineLimit(1).help(commit.author)
                                                    .frame(width: 84, alignment: .leading)
                                                Text(String(commit.id.prefix(8)))
                                                    .help(commit.id)
                                                    .font(.system(size: 10, design: .monospaced))
                                                    .frame(width: 64, alignment: .leading)
                                            }.padding(.horizontal, 10).frame(height: 26)
                                                .background(
                                                    highlighted == commit.id || focusedCommit == commit.id
                                                        ? LoffoPalette.neutralSelection : Color.clear
                                                )
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                            .loffoCursor(.pointingHand)
                                            .focused($focusedCommit, equals: commit.id)
                                            .onKeyPress(.downArrow) {
                                                move(from: commit.id, by: 1, in: proxy)
                                            }
                                            .onKeyPress(.upArrow) { move(from: commit.id, by: -1, in: proxy) }
                                            .onKeyPress(.return) {
                                                inspect(commit)
                                                return .handled
                                            }
                                            .contextMenu {
                                                CommitComparisonMenu(commit: commit, base: $comparisonBase) {
                                                    inspect(commit)
                                                }
                                                Divider()
                                                Button(L10n.text("Copy commit ID")) {
                                                    NSPasteboard.general.clearContents()
                                                    NSPasteboard.general.setString(
                                                        commit.id, forType: .string)
                                                }
                                            }
                                            .accessibilityIdentifier("commit-" + commit.id).id(commit.id)
                                    }
                                    footer.padding(.horizontal, 10)
                                } header: {
                                    HStack(spacing: 8) {
                                        Text(L10n.text("Graph")).frame(width: graphWidth, alignment: .leading)
                                        Text(L10n.text("Description")).frame(
                                            maxWidth: .infinity, alignment: .leading)
                                        Text(L10n.text("Date")).frame(width: 149, alignment: .leading)
                                        Text(L10n.text("Author")).frame(width: 84, alignment: .leading)
                                        Text(L10n.text("Commit")).frame(width: 64, alignment: .leading)
                                    }.padding(.horizontal, 10).frame(height: 28)
                                        .font(LoffoTypography.section).foregroundStyle(LoffoPalette.secondary)
                                        .background(LoffoPalette.canvas).overlay(alignment: .bottom) {
                                            Divider()
                                        }
                                }
                            }
                            .font(LoffoTypography.metadata)
                            .frame(
                                width: needsHorizontalScroll ? minimumTableWidth : nil,
                                alignment: .topLeading
                            )
                            .frame(maxWidth: needsHorizontalScroll ? nil : .infinity, alignment: .topLeading)
                        }
                        .id(model.repositoryHistorySession.snapshotID)
                        .onAppear { if let returningTo { proxy.scrollTo(returningTo, anchor: .center) } }
                    }
                }
            }
        }.background(LoffoPalette.canvas)
            .onChange(of: model.root) {
                comparisonBase = nil
                returningTo = nil
                closeFind()
            }
    }

    private func move(from id: String, by delta: Int, in proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let index = model.repositoryHistory.firstIndex(where: { $0.id == id }),
            model.repositoryHistory.indices.contains(index + delta)
        else { return .ignored }
        let next = model.repositoryHistory[index + delta].id
        proxy.scrollTo(next)
        focusedCommit = next
        return .handled
    }

    private func inspect(_ target: FileCommit) {
        defer { comparisonBase = nil }
        guard comparisonBase?.id != target.id else { return }
        model.inspectedParent = comparisonBase?.id ?? target.parents.first
        model.inspectedGraphCommit = target
    }

    private func closeFind() {
        isFinding = false
        findQuery = ""
        highlighted = nil
    }

    private func branchControls(width: CGFloat) -> some View {
        let compact = width < 650
        let stacked = width < 310
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        let filter = model.repositoryHistoryFilter
        let branchReferences = model.repositoryReferences
            .filter { $0.kind != .tag && (filter.showsRemoteBranches || $0.kind != .remoteBranch) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Canonically equivalent spellings look identical in the menu; show their tips to distinguish them.
        let repeatedNames = Dictionary(grouping: branchReferences, by: \.shortName).filter {
            $0.value.count > 1
        }
        func title(for ref: RepositoryReference) -> String {
            repeatedNames[ref.shortName] == nil
                ? ref.shortName : ref.shortName + " · " + ref.targetCommit.prefix(8)
        }
        let selectedReference = filter.referenceName.flatMap { name in
            model.repositoryReferences.first(where: { $0.matches(name) })
        }
        return layout {
            HStack(spacing: 10) {
                if !compact { Text(L10n.text("Branches:")).foregroundStyle(LoffoPalette.secondary) }
                LoffoToolbarMenu(
                    L10n.text("Branches:"),
                    title: filter.direction.map { L10n.text($0 == .incoming ? "Incoming" : "Outgoing") }
                        ?? selectedReference.map(title) ?? L10n.text("Show All"),
                    items: [
                        ToolbarMenuItem(
                            "all", L10n.text("Show All"), icon: "point.3.connected.trianglepath.dotted",
                            selected: filter.referenceName == nil && filter.direction == nil)
                    ]
                        + branchReferences.map { reference in
                            ToolbarMenuItem(
                                reference.id.base64EncodedString(), title(for: reference),
                                icon: reference.kind == .remoteBranch ? "cloud" : "arrow.triangle.branch",
                                selected: reference.matches(filter.referenceName))
                        }
                ) { id in
                    model.setRepositoryHistoryFilter(
                        RepositoryHistoryFilter(
                            referenceName: branchReferences.first { $0.id.base64EncodedString() == id }?.name,
                            showsRemoteBranches: filter.showsRemoteBranches
                        ))
                }
                .disabled(model.repositoryHistoryIsLoading && model.repositoryReferences.isEmpty)
                .frame(maxWidth: compact ? 115 : 195, alignment: .leading)

                Spacer(minLength: 0)
                LoffoCheckbox(
                    compact ? nil : L10n.text("Show Remote Branches"),
                    iconOnly: compact ? "cloud" : nil,
                    accessibilityLabel: L10n.text("Show Remote Branches"),
                    isOn: Binding(
                        get: { filter.showsRemoteBranches },
                        set: { showsRemote in
                            let selectedReference = filter.referenceName.flatMap { name in
                                showsRemote || !RepositoryReferenceKind.remoteBranch.contains(name)
                                    ? name : nil
                            }
                            model.setRepositoryHistoryFilter(
                                RepositoryHistoryFilter(
                                    referenceName: selectedReference, showsRemoteBranches: showsRemote))
                        }
                    )
                )
                .fixedSize()
            }
            HStack(spacing: stacked ? 6 : 10) {
                if let tracking = model.repositoryHistorySession.tracking {
                    if !compact {
                        Text(verbatim: tracking.name).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(LoffoPalette.secondary).help(tracking.name)
                    }
                    LoffoToolbarMenu(
                        tracking.name, title: "↓\(tracking.behind)  ↑\(tracking.ahead)",
                        items: [
                            ToolbarMenuItem(
                                "all", L10n.text("Show All"), icon: "list.bullet",
                                selected: filter.direction == nil && filter.referenceName == nil),
                            ToolbarMenuItem(
                                "incoming", L10n.format("Incoming (%ld)", tracking.behind),
                                icon: "arrow.down", selected: filter.direction == .incoming),
                            ToolbarMenuItem(
                                "outgoing", L10n.format("Outgoing (%ld)", tracking.ahead),
                                icon: "arrow.up", selected: filter.direction == .outgoing),
                        ]
                    ) { id in
                        model.setRepositoryHistoryFilter(
                            RepositoryHistoryFilter(direction: TrackingDirection(rawValue: id)))
                    }.fixedSize(horizontal: !stacked, vertical: true)
                        .help(
                            L10n.text(
                                "Incoming and outgoing commits relative to the locally recorded upstream"))
                } else if model.repositoryReferences.first(where: {
                    $0.matches(model.repositoryHistoryHeadReference)
                })?.upstream != nil {
                    Image(systemName: "cloud.slash")
                        .accessibilityLabel(L10n.text("Upstream comparison unavailable"))
                        .help(L10n.text("Upstream comparison unavailable"))
                }
                Button {
                    if isFinding { closeFind() } else { isFinding = true }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(isFinding ? LoffoPalette.accent : LoffoPalette.text)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(
                    model.focusesSideEditor == model.graphOnSide
                        ? KeyboardShortcut("f", modifiers: .command) : nil
                )
                .accessibilityLabel(L10n.text("Find in loaded commits"))
                .help(L10n.text("Find in loaded commits"))
                Button {
                    model.setRepositoryHistoryFilter(filter)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("Reload Git Graph"))
                .help(L10n.text("Reload Git Graph"))
            }
        }
        .font(LoffoTypography.metadata)
        .padding(.horizontal, stacked ? 8 : 12)
        .frame(height: stacked ? 62 : 38)
        .background(LoffoPalette.canvas)
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.repositoryReferencesAreLimited {
                Text(
                    String.localizedStringWithFormat(
                        L10n.text(
                            "Showing up to %ld references, including the current branch and its available upstream."
                        ),
                        RepositoryHistoryPage.maximumReferenceCount)
                )
                .foregroundStyle(LoffoPalette.secondary)
            }
            if model.repositoryHistoryIsLoading {
                ProgressView().controlSize(.small)
            } else if let error = Self.footerError(for: model) {
                HStack {
                    Text(error).textSelection(.enabled)
                    Button(L10n.text("Retry")) {
                        if model.repositoryHistoryHasMore {
                            model.loadMoreRepositoryHistory()
                        } else {
                            model.setRepositoryHistoryFilter(model.repositoryHistoryFilter)
                        }
                    }
                    .buttonStyle(.link)
                }
            } else if model.repositoryHistory.isEmpty && model.isRefreshingFiles {
                ProgressView().controlSize(.small)
            } else if model.repositoryHistoryHasMore, let lastCommit = model.repositoryHistory.last {
                Color.clear.frame(maxWidth: .infinity).frame(height: 12)
                    .onGeometryChange(for: Bool.self) { geometry in
                        guard let viewport = geometry.bounds(of: .scrollView) else { return false }
                        return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
                    } action: { visible in
                        if visible, model.repositoryHistory.last?.id == lastCommit.id {
                            model.loadMoreRepositoryHistory()
                        }
                    }
                    .accessibilityRepresentation {
                        Button(L10n.text("Load more commits")) { model.loadMoreRepositoryHistory() }
                    }
                    .id(lastCommit.id)
            } else if model.repositoryHistoryLimitReached {
                Text(
                    String.localizedStringWithFormat(
                        L10n.text("Only the latest %ld commits are shown."),
                        RepositoryHistoryPage.maximumCommitCount)
                )
                .foregroundStyle(LoffoPalette.secondary)
            } else if model.repositoryHistory.isEmpty {
                let title =
                    switch model.repositoryHistoryFilter.direction {
                    case .incoming: L10n.text("No incoming commits")
                    case .outgoing: L10n.text("No outgoing commits")
                    case nil: L10n.text("No commits yet")
                    }
                Text(title).foregroundStyle(LoffoPalette.secondary)
            }
        }
    }

    static func footerError(for model: WorkspaceModel) -> String? {
        model.repositoryHistoryError
    }

    nonisolated static func prioritizedReferences(
        _ references: [RepositoryReference], headReference: String?
    ) -> [RepositoryReference] {
        func rank(_ reference: RepositoryReference) -> Int {
            if reference.matches(headReference) { return 0 }
            switch reference.kind {
            case .localBranch: return 1
            case .tag: return 2
            case .remoteBranch:
                return reference.shortName.hasSuffix("/HEAD") ? 4 : 3
            }
        }
        return references.enumerated().sorted { lhs, rhs in
            let leftRank = rank(lhs.element)
            let rightRank = rank(rhs.element)
            return leftRank != rightRank ? leftRank < rightRank : lhs.offset < rhs.offset
        }.map(\.element)
    }
}

private struct GitReferenceBadge: View {
    let title: String
    let color: Color
    let icon: String?
    var isCurrent = false

    var body: some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(.system(size: 9)).foregroundStyle(color) }
            Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                .font(.system(size: 10, weight: isCurrent ? .semibold : .regular))
        }
        .foregroundStyle(LoffoPalette.text)
        .padding(.horizontal, 5).frame(height: 17)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4).strokeBorder(
                color.opacity(isCurrent ? 0.95 : 0.60), lineWidth: 0.8))
    }
}

private struct GraphCell: View {
    let row: CommitGraphLayout.Row
    let isHead: Bool
    nonisolated static func color(_ lane: Int) -> Color {
        let colors: [Color] = [.blue, .teal, .indigo, .orange, .pink, .purple]
        return colors[lane % colors.count]
    }
    var body: some View {
        Canvas { context, size in
            func point(_ lane: Int, _ y: CGFloat) -> CGPoint { CGPoint(x: 7 + CGFloat(lane) * 12, y: y) }
            let center = point(row.lane, size.height / 2)
            func edge(_ start: CGPoint, _ end: CGPoint, lane: Int) {
                var path = Path()
                path.move(to: start)
                let mid = (start.y + end.y) / 2
                path.addCurve(
                    to: end, control1: CGPoint(x: start.x, y: mid), control2: CGPoint(x: end.x, y: mid))
                context.stroke(path, with: .color(Self.color(lane)), lineWidth: 1.5)
            }
            for lane in row.through { edge(point(lane, 0), point(lane, size.height), lane: lane) }
            if row.entersFromAbove { edge(point(row.lane, 0), center, lane: row.lane) }
            for lane in row.parents { edge(center, point(lane, size.height), lane: lane) }
            let radius: CGFloat = isHead ? 4 : 3
            let dot = Path(
                ellipseIn: CGRect(
                    x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(dot, with: .color(isHead ? LoffoPalette.canvas : Self.color(row.lane)))
            if isHead { context.stroke(dot, with: .color(Self.color(row.lane)), lineWidth: 2) }
        }.accessibilityHidden(true)
    }
}
