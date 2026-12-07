import LoffoDesignSystem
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

struct GitGraphTabs: View {
    @ObservedObject var model: WorkspaceModel
    var body: some View {
        HStack(spacing: 2) {
            let documentSelected = !model.isGitLogPresented
            Button {
                model.showDocumentTab()
            } label: {
                Label(
                    model.displayedDocumentPath.map { ($0 as NSString).lastPathComponent }
                        ?? L10n.text("Changes"),
                    systemImage: "doc"
                )
                .lineLimit(1).padding(.horizontal, 10).frame(height: 32)
                .foregroundStyle(documentSelected ? LoffoPalette.text : LoffoPalette.secondary)
                .background(
                    documentSelected ? LoffoPalette.selection : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
            }
            .accessibilityAddTraits(documentSelected ? [.isSelected] : [])
            HStack(spacing: 0) {
                Button {
                    model.setGitLogPresented(true)
                } label: {
                    HStack(spacing: 5) {
                        CommitGraphIcon(multicolor: true).frame(width: 15, height: 15)
                        Text(L10n.text("Git Graph"))
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: 32, alignment: .leading)
                    .foregroundStyle(model.isGitLogPresented ? LoffoPalette.text : LoffoPalette.secondary)
                }
                .accessibilityAddTraits(model.isGitLogPresented ? [.isSelected] : [])
                .buttonStyle(.plain)
                Button {
                    model.setGitLogPresented(false)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(LoffoPalette.secondary)
                        .frame(width: 24, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Close Git Graph"))
                .help(L10n.text("Close Git Graph"))
            }
            .padding(.trailing, 2)
            .frame(minWidth: 124, minHeight: 32, alignment: .leading)
            .frame(height: 32)
            .background(
                model.isGitLogPresented ? LoffoPalette.selection : .clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
            Spacer(minLength: 0)
        }.font(.system(size: 11)).buttonStyle(.plain)
            .background(LoffoPalette.sidebarSurface)
    }
}
