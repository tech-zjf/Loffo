import SwiftUI

struct MarkdownPreviewIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let outline = rect.insetBy(dx: 0.75, dy: 0.75)
        let seam = outline.midX - 1
        let textStart = seam + 2.5
        var icon = Path(roundedRect: outline, cornerRadius: 2.5)
        icon.move(to: CGPoint(x: seam, y: outline.minY))
        icon.addLine(to: CGPoint(x: seam, y: outline.maxY))
        icon.move(to: CGPoint(x: textStart, y: outline.midY - 1.65))
        icon.addLine(to: CGPoint(x: outline.maxX - 2.5, y: outline.midY - 1.65))
        icon.move(to: CGPoint(x: textStart, y: outline.midY + 1.65))
        icon.addLine(to: CGPoint(x: outline.maxX - 4, y: outline.midY + 1.65))
        return icon
    }
}
