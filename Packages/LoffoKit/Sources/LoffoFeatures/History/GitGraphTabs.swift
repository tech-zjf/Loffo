import LoffoDesignSystem
import LoffoEditorUI
import SwiftUI

struct CommitGraphIcon: View {
    var multicolor = false
    var body: some View {
        Canvas { context, size in
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * size.width, y: y * size.height)
            }
            let trunk: GraphicsContext.Shading = multicolor ? .color(.teal) : .foreground
            let branch: GraphicsContext.Shading = multicolor ? .color(.indigo) : .foreground
            let side: GraphicsContext.Shading = multicolor ? .color(.green) : .foreground
            func track(_ x: CGFloat, from start: CGFloat, to end: CGFloat, ink: GraphicsContext.Shading) {
                var path = Path()
                path.move(to: point(x, start))
                path.addLine(to: point(x, end))
                context.stroke(path, with: ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
            func node(_ x: CGFloat, _ y: CGFloat, ink: GraphicsContext.Shading) {
                let p = point(x, y)
                context.fill(
                    Path(ellipseIn: CGRect(x: p.x - 1.8, y: p.y - 1.8, width: 3.6, height: 3.6)), with: ink)
            }
            track(0.19, from: 0.24, to: 0.92, ink: trunk)
            track(0.47, from: 0.12, to: 0.92, ink: branch)
            var fork = Path()
            fork.move(to: point(0.19, 0.50))
            fork.addCurve(to: point(0.85, 0.80), control1: point(0.43, 0.55), control2: point(0.67, 0.60))
            context.stroke(fork, with: side, lineWidth: 1.5)
            node(0.47, 0.14, ink: branch)
            node(0.19, 0.50, ink: trunk)
            node(0.85, 0.80, ink: side)
        }.accessibilityHidden(true)
    }
}

struct EditorTabStrip: View, Equatable {
    @Environment(\.windowFill) private var windowFill
    let model: WorkspaceModel
    let side: Bool
    private let group: EditorTabs
    private let tabRevision: UUID
    private let history: WorkspaceModel.HistoryTab
    private let stagedRow: StagingRow.ID?
    private let staging: Bool
    private let focused: Bool

    init(model: WorkspaceModel, side: Bool = false) {
        self.model = model
        self.side = side
        self.group = side ? model.sideTabs : model.tabs
        self.tabRevision = group.revision
        self.history = side == model.graphOnSide ? model.historyTab : .closed
        self.stagedRow = side ? nil : model.staging.selection
        self.staging = !side && model.staging.active
        self.focused = model.hasSideGroup && model.focusesSideEditor == side
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.side == rhs.side && lhs.tabRevision == rhs.tabRevision
            && lhs.history == rhs.history && lhs.staging == rhs.staging && lhs.stagedRow == rhs.stagedRow
            && lhs.focused == rhs.focused
    }

    private var graphSelected: Bool { history == .active }

    private var selectedTabIndex: Int? {
        if graphSelected { return group.items.endIndex }
        if staging { return nil }
        return group.activeIndex
    }

    var body: some View {
        HStack(spacing: 4) {
            let widths = group.items.map(\.tabWidth) + (history == .closed ? [] : [124])
            HorizontalTabViewport(
                widths: widths, spacing: 3, selection: graphSelected ? nil : group.active,
                selectedIndex: selectedTabIndex,
                doubleClickBackground: windowFill?.toggle
            ) { range in
                HStack(spacing: 3) {
                    ForEach(group.items[range.clamped(to: group.items.indices)]) { item in
                        DocumentTab(
                            model: model, destination: item.id, side: side, pinned: item.pinned,
                            active: item.id == group.active && !graphSelected && !staging
                        ).equatable().frame(width: item.tabWidth)
                    }
                    if range.contains(group.items.endIndex) { graphTab }
                }.font(LoffoTypography.metadata).buttonStyle(.plain)
                    .frame(height: 26)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .padding(.leading, 6)
            .clipped()

            Group {
                if side {
                    LoffoIconButton(
                        systemImage: "xmark.rectangle",
                        label: L10n.text("Close editor group"),
                        size: 24,
                        iconSize: 11.5
                    ) {
                        model.closeSideEditor()
                    }
                } else if graphSelected {
                    LoffoIconButton(
                        systemImage: "sidebar.right",
                        label: L10n.text("Split editor"),
                        size: 24,
                        iconSize: 11.5
                    ) {
                        model.placeGraph(toSide: true)
                    }
                } else if staging, let row = stagedRow,
                    let path = model.staging.rows.byID[row]?.path
                {
                    LoffoIconButton(
                        systemImage: "sidebar.right",
                        label: L10n.text("Split editor"),
                        size: 24,
                        iconSize: 11.5
                    ) {
                        model.openEditor(EditorDestination(path: path, kind: .index(row)), toSide: true)
                    }
                } else if let target = group.active {
                    LoffoIconButton(
                        systemImage: "sidebar.right",
                        label: L10n.text("Split editor"),
                        size: 24,
                        iconSize: 11.5
                    ) {
                        model.openEditor(target, toSide: true)
                    }
                }
            }
            .padding(.trailing, 6)
        }
        .frame(height: LoffoMetrics.tabStrip)
        .font(LoffoTypography.metadata)
        .buttonStyle(.plain)
        .background(LoffoPalette.sidebarSurface)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(focused ? LoffoPalette.accent.opacity(0.65) : LoffoPalette.border.opacity(0.8))
                .frame(height: focused ? 1.5 : 0.5)
                .allowsHitTesting(false)
        }
    }

    private var graphTab: some View {
        HStack(spacing: 0) {
            Button {
                model.placeGraph(toSide: side)
            } label: {
                HStack(spacing: 5) {
                    CommitGraphIcon(multicolor: true).frame(width: 14, height: 14)
                    Text(L10n.text("Git Graph"))
                        .font(.system(size: 11.5, weight: graphSelected ? .medium : .regular))
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
            }
            .accessibilityAddTraits(graphSelected ? [.isSelected] : [])
            .loffoCursor(.pointingHand)
            tabTool("xmark", "Close Git Graph") { model.setGitLogPresented(false) }
        }
        .frame(width: 124, height: 26)
        .foregroundStyle(graphSelected ? LoffoPalette.text : LoffoPalette.secondary)
        .background(
            graphSelected ? LoffoPalette.canvas : .clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay {
            if graphSelected {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.6)
            }
        }
        .onDrag { model.editorDrag.begin(.graph) }
    }
}

@MainActor private func tabTool(_ symbol: String, _ label: String, action: @escaping () -> Void)
    -> some View
{
    Button(action: action) {
        Image(systemName: symbol)
            .font(.system(size: 9.5, weight: .medium))
            .frame(width: 22, height: 26)
            .contentShape(Rectangle())
    }
    .foregroundStyle(LoffoPalette.secondary)
    .loffoCursor(.pointingHand)
    .accessibilityLabel(L10n.text(label))
    .help(L10n.text(label))
}

/// Menus, drag delegates and actions capture just one destination. A selection change
/// invalidates the previous and next tab without rebuilding every inactive tab's controls.
private struct DocumentTab: View, Equatable {
    let model: WorkspaceModel
    let destination: EditorDestination
    let side: Bool
    let pinned: Bool
    let active: Bool

    @State private var isHovered = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.side == rhs.side && lhs.active == rhs.active
            && lhs.pinned == rhs.pinned && lhs.destination == rhs.destination
    }

    private var tabIcon: String {
        destination.kind == .source ? "doc.text" : "plus.forwardslash.minus"
    }

    private var tabIconColor: Color {
        if destination.kind != .source {
            return active ? LoffoPalette.modified : LoffoPalette.secondary.opacity(0.8)
        }
        return active ? LoffoPalette.text.opacity(0.75) : LoffoPalette.secondary.opacity(0.75)
    }

    private var tabBackground: Color {
        if active { return LoffoPalette.canvas }
        if isHovered { return LoffoPalette.hoverSurface }
        return .clear
    }

    var body: some View {
        let title = destination.title
        return HStack(spacing: 0) {
            Button {
                model.openEditor(destination, toSide: side)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: tabIcon)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(tabIconColor)
                        .frame(width: 14)
                    Text(verbatim: title)
                        .font(.system(size: 11.5, weight: active ? .medium : .regular))
                        .italic(!pinned)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { pin(destination) })
            .loffoCursor(.pointingHand)
            .accessibilityIdentifier((side ? "side-tab-" : "tab-") + destination.path)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityAddTraits(active ? [.isSelected] : [])
            .accessibilityAction(named: Text(L10n.text("Keep tab open"))) { pin(destination) }
            .help(destination.tooltip)
            tabTool("xmark", "Close tab") { model.closeEditor(destination, side: side) }
                .opacity(active || isHovered ? 1.0 : 0.45)
        }
        .onHover { isHovered = $0 }
        .onDrag { model.editorDrag.begin(.tab(destination, side: side)) }
        .foregroundStyle(active ? LoffoPalette.text : LoffoPalette.secondary)
        .background(tabBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            if active {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(LoffoPalette.border.opacity(0.85), lineWidth: 0.6)
            }
        }
        .contextMenu {
            Button(L10n.text("Keep tab open")) { pin(destination) }.disabled(pinned)
            if !side {
                Button(
                    L10n.text("Split editor")
                ) {
                    model.openEditor(destination, toSide: true)
                }
            }
            Button(L10n.text("Close tab")) { model.closeEditor(destination, side: side) }
            Divider()
            ExternalFileActionsMenu(rootURL: model.root, relativePath: destination.path)
        }
        .modifier(EditorDropArea(model: model, side: side, before: destination, tab: true))
    }

    private func pin(_ id: EditorDestination) {
        if side { model.sideTabs.pin(id) } else { model.tabs.pin(id) }
    }
}
