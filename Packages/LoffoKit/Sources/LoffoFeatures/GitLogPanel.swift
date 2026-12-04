import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct GitLogPanel: View {
    @ObservedObject var model: WorkspaceModel

    var body: some View {
        GeometryReader { geometry in
            let graphWidth = max(48, CGFloat(model.graphLayout.width) * 12 + 12)
            let tableWidth = max(geometry.size.width, graphWidth + 415)
            LoffoScrollView(axes: [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(model.repositoryHistory) { commit in
                            HStack(spacing: 8) {
                                if let row = model.graphLayout.rows[commit.id] {
                                    GraphCell(row: row).frame(width: graphWidth)
                                }
                                Text(commit.subject).lineLimit(1).help(commit.subject)
                                    .font(LoffoTypography.listRow)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(
                                    commit.committedAt?.formatted(date: .abbreviated, time: .shortened) ?? ""
                                )
                                .monospacedDigit().lineLimit(1)
                                .frame(width: 120, alignment: .leading)
                                Text(commit.author).lineLimit(1).help(commit.author)
                                    .frame(width: 84, alignment: .leading)
                                Text(String(commit.id.prefix(8))).font(.system(size: 10, design: .monospaced))
                                    .frame(width: 64, alignment: .leading)
                            }.textSelection(.enabled).accessibilityElement(children: .combine)
                                .padding(.horizontal, 10).frame(height: 26)
                        }
                        footer.padding(.horizontal, 10)
                    } header: {
                        HStack(spacing: 8) {
                            Text(L10n.text("Graph")).frame(width: graphWidth, alignment: .leading)
                            Text(L10n.text("Description")).frame(maxWidth: .infinity, alignment: .leading)
                            Text(L10n.text("Date")).frame(width: 120, alignment: .leading)
                            Text(L10n.text("Author")).frame(width: 84, alignment: .leading)
                            Text(L10n.text("Commit")).frame(width: 64, alignment: .leading)
                        }.padding(.horizontal, 10).frame(height: 28)
                            .font(LoffoTypography.section).foregroundStyle(LoffoPalette.secondary)
                            .background(LoffoPalette.canvas).overlay(alignment: .bottom) { Divider() }
                    }
                }.font(LoffoTypography.metadata).frame(width: tableWidth, alignment: .topLeading)
            }
        }.background(LoffoPalette.canvas)
    }

    @ViewBuilder private var footer: some View {
        if let error = model.repositoryHistoryError ?? model.changesError {
            Text(error).textSelection(.enabled)
        } else if model.repositoryHistoryIsLoading
            || (model.repositoryHistory.isEmpty && model.isRefreshingFiles)
        {
            ProgressView().controlSize(.small)
        } else if model.repositoryHistoryHasMore {
            Button(L10n.text("Load more commits")) { model.loadMoreRepositoryHistory() }
        } else if model.repositoryHistoryLimitReached {
            Text(
                String.localizedStringWithFormat(
                    L10n.text("Only the latest %ld commits are shown."),
                    RepositoryHistoryPage.maximumCommitCount)
            )
            .foregroundStyle(LoffoPalette.secondary)
        } else if model.repositoryHistory.isEmpty {
            Text(L10n.text("No commits yet")).foregroundStyle(LoffoPalette.secondary)
        }
    }
}

private struct GraphCell: View {
    let row: CommitGraphLayout.Row
    private let colors = [Color.accentColor, .teal, .indigo, .orange, .pink]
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
                context.stroke(path, with: .color(colors[lane % colors.count]), lineWidth: 1.5)
            }
            for lane in row.through { edge(point(lane, 0), point(lane, size.height), lane: lane) }
            if row.entersFromAbove { edge(point(row.lane, 0), center, lane: row.lane) }
            for lane in row.parents { edge(center, point(lane, size.height), lane: lane) }
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)),
                with: .color(colors[row.lane % colors.count]))
        }.accessibilityHidden(true)
    }
}
