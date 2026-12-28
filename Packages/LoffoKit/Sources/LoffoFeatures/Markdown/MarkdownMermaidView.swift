import LoffoDesignSystem
import LoffoDomain
import SwiftUI

/// Renders precomputed Mermaid flowchart/state/sequence layouts natively via SwiftUI `Canvas`.
/// All parsing and graph layout run off `@MainActor` inside `MarkdownCodeBlock`'s admitted `.task`.
struct MarkdownMermaidView: View {
    let layout: MermaidComputedLayout
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch layout {
        case .flowchart(let flow):
            FlowchartCanvas(layout: flow, isDark: colorScheme == .dark)
                .frame(width: flow.canvasSize.width, height: flow.canvasSize.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("Mermaid flowchart diagram"))
        case .sequence(let sequence):
            SequenceCanvas(layout: sequence, isDark: colorScheme == .dark)
                .frame(width: sequence.canvasSize.width, height: sequence.canvasSize.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.text("Mermaid sequence diagram"))
        }
    }
}

private struct FlowchartCanvas: View {
    let layout: MermaidFlowLayout
    let isDark: Bool

    var body: some View {
        Canvas { context, _ in
            let nodeFill = isDark ? Color(red: 0.14, green: 0.15, blue: 0.18) : Color.white
            let nodeStroke =
                isDark
                ? Color(red: 0.28, green: 0.31, blue: 0.37)
                : Color(red: 0.80, green: 0.82, blue: 0.86)
            let edgeColor =
                isDark
                ? Color(red: 0.56, green: 0.60, blue: 0.68)
                : Color(red: 0.43, green: 0.46, blue: 0.53)
            let textColor =
                isDark
                ? Color(red: 0.92, green: 0.93, blue: 0.96)
                : Color(red: 0.13, green: 0.15, blue: 0.19)
            let subFill =
                isDark
                ? Color.white.opacity(0.025)
                : Color.black.opacity(0.022)
            let subStroke =
                isDark
                ? Color.white.opacity(0.12)
                : Color.black.opacity(0.10)
            let labelBg =
                isDark
                ? Color(red: 0.11, green: 0.12, blue: 0.14)
                : Color(red: 0.97, green: 0.97, blue: 0.98)

            // 1. Subgraph containers
            for sub in layout.subgraphs {
                let path = Path(roundedRect: sub.frame, cornerRadius: 8)
                context.fill(path, with: .color(subFill))
                context.stroke(
                    path, with: .color(subStroke),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                let title = Text(verbatim: sub.title)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(edgeColor)
                context.draw(
                    title,
                    at: CGPoint(x: sub.frame.minX + 10, y: sub.frame.minY + 11),
                    anchor: .leading)
            }

            // 2. Edges & arrowheads
            for routed in layout.edges {
                var path = Path()
                path.move(to: routed.start)
                path.addCurve(
                    to: routed.end, control1: routed.control1, control2: routed.control2)
                let strokeWidth: CGFloat = routed.edge.lineStyle == .thick ? 2.1 : 1.35
                let dash: [CGFloat] = routed.edge.lineStyle == .dotted ? [4, 3] : []
                context.stroke(
                    path, with: .color(edgeColor),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, dash: dash))

                if routed.edge.arrow == .arrow || routed.edge.arrow == .bidirectional {
                    drawArrowhead(
                        in: &context, tip: routed.end, from: routed.control2, color: edgeColor)
                }
                if routed.edge.arrow == .bidirectional {
                    drawArrowhead(
                        in: &context, tip: routed.start, from: routed.control1, color: edgeColor)
                }

                if let label = routed.edge.label, !label.isEmpty {
                    let resolved = context.resolve(
                        Text(verbatim: label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(textColor))
                    let sz = resolved.measure(in: CGSize(width: 200, height: 60))
                    let pill = CGRect(
                        x: routed.labelCenter.x - sz.width / 2 - 6,
                        y: routed.labelCenter.y - sz.height / 2 - 2.5,
                        width: sz.width + 12,
                        height: sz.height + 5)
                    let pillPath = Path(roundedRect: pill, cornerRadius: 5)
                    context.fill(pillPath, with: .color(labelBg))
                    context.stroke(pillPath, with: .color(nodeStroke.opacity(0.7)), lineWidth: 0.75)
                    context.draw(resolved, at: routed.labelCenter, anchor: .center)
                }
            }

            // 3. Nodes
            for item in layout.nodes {
                let rect = item.frame
                if item.node.shape == .stateTerminal {
                    let circle = Path(ellipseIn: rect)
                    context.fill(circle, with: .color(LoffoPalette.accent))
                    continue
                }
                let shapePath = nodeShapePath(item.node.shape, in: rect)
                context.fill(shapePath, with: .color(nodeFill))
                context.stroke(shapePath, with: .color(nodeStroke), lineWidth: 1.15)

                if item.node.shape == .cylinder {
                    let capRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 10)
                    context.stroke(
                        Path(ellipseIn: capRect), with: .color(nodeStroke), lineWidth: 1.0)
                }
            }
        }
        .overlay {
            ZStack(alignment: .topLeading) {
                ForEach(layout.nodes, id: \.node.id) { item in
                    if item.node.shape != .stateTerminal {
                        Text(verbatim: item.node.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(
                                isDark
                                    ? Color(red: 0.92, green: 0.93, blue: 0.96)
                                    : Color(red: 0.13, green: 0.15, blue: 0.19)
                            )
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .padding(.horizontal, 8)
                            .offset(y: item.node.shape == .cylinder ? 3 : 0)
                            .frame(width: item.frame.width, height: item.frame.height)
                            .position(x: item.frame.midX, y: item.frame.midY)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func nodeShapePath(_ shape: MermaidNodeShape, in rect: CGRect) -> Path {
        switch shape {
        case .rectangle:
            return Path(roundedRect: rect, cornerRadius: 5)
        case .rounded:
            return Path(roundedRect: rect, cornerRadius: 10)
        case .stadium:
            return Path(roundedRect: rect, cornerRadius: rect.height / 2)
        case .circle, .stateTerminal:
            return Path(ellipseIn: rect)
        case .diamond:
            var p = Path()
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            p.closeSubpath()
            return p
        case .hexagon:
            let inset: CGFloat = min(14, rect.width * 0.18)
            var p = Path()
            p.move(to: CGPoint(x: rect.minX + inset, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            p.closeSubpath()
            return p
        case .cylinder:
            var p = Path()
            let ry: CGFloat = 5
            p.move(to: CGPoint(x: rect.minX, y: rect.minY + ry))
            p.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: rect.minY + ry),
                control: CGPoint(x: rect.midX, y: rect.minY - ry))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - ry))
            p.addQuadCurve(
                to: CGPoint(x: rect.minX, y: rect.maxY - ry),
                control: CGPoint(x: rect.midX, y: rect.maxY + ry))
            p.closeSubpath()
            return p
        }
    }
}

private struct SequenceCanvas: View {
    let layout: MermaidSequenceLayout
    let isDark: Bool

    var body: some View {
        let boxFill = isDark ? Color(red: 0.14, green: 0.15, blue: 0.18) : Color.white
        let boxStroke =
            isDark
            ? Color(red: 0.28, green: 0.31, blue: 0.37)
            : Color(red: 0.80, green: 0.82, blue: 0.86)
        let lineColor =
            isDark
            ? Color(red: 0.56, green: 0.60, blue: 0.68)
            : Color(red: 0.43, green: 0.46, blue: 0.53)
        let textColor =
            isDark
            ? Color(red: 0.92, green: 0.93, blue: 0.96)
            : Color(red: 0.13, green: 0.15, blue: 0.19)
        let noteFill =
            isDark
            ? Color(red: 0.22, green: 0.19, blue: 0.12)
            : Color(red: 0.995, green: 0.975, blue: 0.91)
        let noteStroke =
            isDark
            ? Color(red: 0.45, green: 0.37, blue: 0.20)
            : Color(red: 0.90, green: 0.83, blue: 0.65)

        Canvas { context, _ in
            for col in layout.columns {
                var lifeline = Path()
                lifeline.move(to: CGPoint(x: col.centerX, y: layout.lifelineTop))
                lifeline.addLine(to: CGPoint(x: col.centerX, y: layout.lifelineBottom))
                context.stroke(
                    lifeline, with: .color(boxStroke),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            for group in layout.groups {
                let rectPath = Path(roundedRect: group.frame, cornerRadius: 6)
                context.stroke(rectPath, with: .color(boxStroke), lineWidth: 1)
                let badgeRect = CGRect(
                    x: group.frame.minX, y: group.frame.minY, width: 44, height: 18)
                context.fill(
                    Path(roundedRect: badgeRect, cornerRadius: 4),
                    with: .color(boxStroke.opacity(0.35)))
                context.draw(
                    Text(verbatim: group.kind)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(textColor),
                    at: CGPoint(x: badgeRect.midX, y: badgeRect.midY), anchor: .center)
                if !group.label.isEmpty {
                    context.draw(
                        Text(verbatim: "[\(group.label)]")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(lineColor),
                        at: CGPoint(x: badgeRect.maxX + 8, y: badgeRect.midY), anchor: .leading)
                }
                for div in group.dividers {
                    var dPath = Path()
                    dPath.move(to: CGPoint(x: group.frame.minX, y: div.y))
                    dPath.addLine(to: CGPoint(x: group.frame.maxX, y: div.y))
                    context.stroke(
                        dPath, with: .color(boxStroke),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    if !div.label.isEmpty {
                        context.draw(
                            Text(verbatim: "[\(div.label)]")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(lineColor),
                            at: CGPoint(x: group.frame.minX + 10, y: div.y + 10),
                            anchor: .leading)
                    }
                }
            }

            for msg in layout.messages {
                let dash: [CGFloat] = msg.dotted ? [4, 3] : []
                if abs(msg.fromX - msg.toX) < 1 {
                    var loop = Path()
                    let p0 = CGPoint(x: msg.fromX, y: msg.y)
                    let p1 = CGPoint(x: msg.fromX + 34, y: msg.y)
                    let p2 = CGPoint(x: msg.fromX + 34, y: msg.y + 16)
                    let p3 = CGPoint(x: msg.fromX, y: msg.y + 16)
                    loop.move(to: p0)
                    loop.addLine(to: p1)
                    loop.addLine(to: p2)
                    loop.addLine(to: p3)
                    context.stroke(
                        loop, with: .color(lineColor),
                        style: StrokeStyle(lineWidth: 1.3, dash: dash))
                    drawArrowhead(
                        in: &context, tip: p3, from: p2, color: lineColor, open: msg.openArrow)
                    if !msg.label.isEmpty {
                        context.draw(
                            Text(verbatim: msg.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(textColor),
                            at: CGPoint(x: msg.fromX + 8, y: msg.y - 8), anchor: .leading)
                    }
                } else {
                    var line = Path()
                    let start = CGPoint(x: msg.fromX, y: msg.y)
                    let end = CGPoint(x: msg.toX, y: msg.y)
                    line.move(to: start)
                    line.addLine(to: end)
                    context.stroke(
                        line, with: .color(lineColor),
                        style: StrokeStyle(lineWidth: 1.35, dash: dash))
                    drawArrowhead(
                        in: &context, tip: end, from: start, color: lineColor, open: msg.openArrow)
                    if !msg.label.isEmpty {
                        context.draw(
                            Text(verbatim: msg.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(textColor),
                            at: CGPoint(x: (msg.fromX + msg.toX) / 2, y: msg.y - 9),
                            anchor: .center)
                    }
                }
            }

            for note in layout.notes {
                let p = Path(roundedRect: note.frame, cornerRadius: 5)
                context.fill(p, with: .color(noteFill))
                context.stroke(p, with: .color(noteStroke), lineWidth: 1)
                context.draw(
                    Text(verbatim: note.text)
                        .font(.system(size: 10.5))
                        .foregroundStyle(textColor),
                    at: CGPoint(x: note.frame.midX, y: note.frame.midY), anchor: .center)
            }

            for col in layout.columns {
                for rect in [col.headerFrame, col.footerFrame] {
                    let path = Path(roundedRect: rect, cornerRadius: 7)
                    context.fill(path, with: .color(boxFill))
                    context.stroke(path, with: .color(boxStroke), lineWidth: 1.15)
                    context.draw(
                        Text(verbatim: col.participant.label)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(textColor),
                        at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
                }
            }
        }
    }
}

private func drawArrowhead(
    in context: inout GraphicsContext,
    tip: CGPoint,
    from origin: CGPoint,
    color: Color,
    open: Bool = false
) {
    let dx = tip.x - origin.x
    let dy = tip.y - origin.y
    let len = hypot(dx, dy)
    guard len > 0.001 else { return }
    let angle = atan2(dy, dx)
    let arrowLength: CGFloat = 7.5
    let spread: CGFloat = .pi / 6.2
    let p1 = CGPoint(
        x: tip.x - arrowLength * cos(angle - spread),
        y: tip.y - arrowLength * sin(angle - spread))
    let p2 = CGPoint(
        x: tip.x - arrowLength * cos(angle + spread),
        y: tip.y - arrowLength * sin(angle + spread))

    var head = Path()
    head.move(to: p1)
    head.addLine(to: tip)
    head.addLine(to: p2)
    if open {
        context.stroke(
            head, with: .color(color),
            style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
    } else {
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }
}
