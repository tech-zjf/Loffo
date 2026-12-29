import LoffoDesignSystem
import LoffoDomain
import SwiftUI

struct GoToLinePanel: View {
    let totalLines: Int
    let onGo: (Int) -> Void
    let onDismiss: () -> Void

    @State private var input = ""
    @FocusState private var focused: Bool

    static func parseLine(_ raw: String, maximumLine: Int) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let linePart = trimmed.split(separator: ":").first.map(String.init) ?? trimmed
        let stripped =
            linePart.hasPrefix("L") || linePart.hasPrefix("l")
            ? String(linePart.dropFirst()) : linePart
        guard let number = Int(stripped), number >= 1 else { return nil }
        return min(number, max(1, maximumLine))
    }

    var body: some View {
        LoffoModalCard(width: 400, zIndex: 22, onDismiss: onDismiss) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LoffoPalette.accent)
                    TextField(
                        L10n.format("Go to line (1–%ld)", max(1, totalLines)),
                        text: $input
                    )
                    .font(LoffoTypography.body)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(submit)
                    .accessibilityLabel(L10n.text("Go to line"))

                    LoffoKeycapBadge("Esc")
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).stroke(LoffoPalette.border, lineWidth: 1)
                }

                Text(L10n.text("Type a line number (e.g. 142 or L142) and press Return."))
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.horizontal, 4)
            }
            .padding(10)
        }
        .task {
            await Task.yield()
            focused = true
        }
    }

    private func submit() {
        guard let line = Self.parseLine(input, maximumLine: totalLines) else { return }
        onGo(line)
    }
}
