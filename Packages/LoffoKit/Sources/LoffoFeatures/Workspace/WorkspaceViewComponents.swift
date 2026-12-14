import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

struct BrandMark: View {
    private static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "LoffoMark", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()
    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).resizable().scaledToFit()
                .frame(width: LoffoMetrics.brandMark, height: LoffoMetrics.brandMark)
                .accessibilityLabel(L10n.text("Loffo"))
        }
    }
}

struct PathTooltip: ViewModifier {
    let text: String
    @Binding var isPinned: Bool

    init(text: String, isPinned: Binding<Bool> = .constant(false)) {
        self.text = text
        _isPinned = isPinned
    }
    @State private var hover = PathTooltipHoverState()

    func body(content: Content) -> some View {
        content
            .onHover { hover.hoverChanged($0) }
            .task(id: hover.isHovering) {
                guard hover.isHovering else { return }
                do {
                    try await Task.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                hover.revealAfterDelay()
            }
            .loffoPopover(
                isPresented: presentation, arrowEdge: .leading, accessibilityTitle: text, cornerRadius: 7
            ) {
                PathTooltipCard(text: text)
            }
            .onAppear {
                #if DEBUG
                    if ProcessInfo.processInfo.environment["LOFFO_SMOKE_TOOLTIP"] == text {
                        hover.hoverChanged(true)
                        hover.revealAfterDelay()
                    }
                #endif
            }
            .onDisappear {
                hover.reset()
            }
    }

    private var presentation: Binding<Bool> {
        Binding(
            get: { hover.isPresented || isPinned },
            set: { visible in
                if visible {
                    hover.hoverChanged(true)
                    hover.revealAfterDelay()
                } else {
                    hover.hoverChanged(false)
                }
                if !visible { isPinned = false }
            })
    }
}

struct PathTooltipCard: View {
    let text: String

    private var textWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11.5)
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return min(296, max(80, natural))
    }

    var body: some View {
        LoffoScrollView {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(LoffoPalette.text)
                .frame(width: textWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: 320, maxHeight: 174)
        .fixedSize()
    }
}

struct OutlineSymbolRow: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(width: 324, alignment: .leading)
            .clipped()
            .textSelection(.enabled)
            .help(name)
    }
}
