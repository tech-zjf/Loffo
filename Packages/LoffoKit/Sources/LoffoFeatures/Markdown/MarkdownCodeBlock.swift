import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import SwiftUI

struct MarkdownCodeBlock: View {
    let language: String?
    let text: String
    var syntax: (any SyntaxProviding)?
    var isWindowVisible = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.markdownTableAdmission) private var admission
    @State private var highlights: (key: MarkdownCodeIdentity, spans: [SyntaxSpan])?
    @State private var mermaidResult: (key: MarkdownCodeIdentity, layout: MermaidComputedLayout?)?
    @State private var showsMermaidSource = false

    private var identity: MarkdownCodeIdentity { .init(text: text, language: language) }
    @StateObject private var feedback = CopyPathFeedback(duration: .seconds(1.7))

    private var visibleText: String { text.last?.isNewline == true ? String(text.dropLast()) : text }

    private var activeMermaidLayout: MermaidComputedLayout? {
        guard mermaidResult?.key == identity else { return nil }
        return mermaidResult?.layout
    }

    var body: some View {
        let diagramLayout = activeMermaidLayout
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(verbatim: languageLabel)
                    .font(.system(size: 10, design: .monospaced)).tracking(0.2)
                    .lineLimit(1).truncationMode(.tail).help(languageLabel)
                Spacer(minLength: 12)
                if diagramLayout != nil {
                    HStack(spacing: 2) {
                        mermaidModePill(
                            title: L10n.text("Diagram"), active: !showsMermaidSource
                        ) {
                            showsMermaidSource = false
                        }
                        mermaidModePill(
                            title: L10n.text("Source"), active: showsMermaidSource
                        ) {
                            showsMermaidSource = true
                        }
                    }
                    .padding(2)
                    .background(
                        MarkdownPreviewPalette.codeBorder.opacity(0.45),
                        in: RoundedRectangle(cornerRadius: 5))
                }
                Button {
                    feedback.copy(text) { value in
                        NSPasteboard.general.clearContents()
                        return NSPasteboard.general.setString(value, forType: .string)
                    }
                } label: {
                    Text(L10n.text(feedback.isCopied ? "Copied" : "Copy"))
                        .font(.system(size: 10))
                }.buttonStyle(.plain)
                    .loffoCursor(.pointingHand)
                    .accessibilityLabel(L10n.text("Copy code"))
            }
            .foregroundStyle(MarkdownPreviewPalette.muted)
            .padding(.horizontal, 15).frame(height: 31)
            .background(MarkdownPreviewPalette.codeHeader)
            Rectangle().fill(MarkdownPreviewPalette.codeBorder).frame(height: 1).accessibilityHidden(true)
            if let diagramLayout, !showsMermaidSource {
                LoffoScrollView(axes: .horizontal) {
                    MarkdownMermaidView(layout: diagramLayout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .fixedSize(horizontal: false, vertical: true)
                .loffoScrollCornerClearance(9, edges: .horizontal)
            } else {
                LoffoScrollView(axes: .horizontal) {
                    ReadOnlyRichText(text: attributed, wraps: false)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 18).padding(.vertical, 16)
                }.fixedSize(horizontal: false, vertical: true)
                    .loffoScrollCornerClearance(9, edges: .horizontal)
            }
        }
        .background(MarkdownPreviewPalette.codeFill)
        .clipShape(.rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(MarkdownPreviewPalette.codeBorder)
                .allowsHitTesting(false)
        }
        .task(id: isWindowVisible ? identity : nil) {
            guard isWindowVisible else { return }
            if MermaidDiagramParser.isMermaidLanguage(language), mermaidResult?.key != identity {
                let source = visibleText
                let cost = max(65_536, source.utf8.count * 4)
                let computed = try? await admission.run(memory: .estimate(cost)) {
                    MermaidComputedLayout.compute(source: source)
                }
                guard !Task.isCancelled else { return }
                mermaidResult = (identity, computed ?? nil)
            }
            guard let syntax, let suffix = Self.suffix(language), highlights?.key != identity else {
                return
            }
            let snapshot = TextSnapshot(
                url: URL(fileURLWithPath: "/markdown-snippet/snippet.\(suffix)"), version: 0,
                text: visibleText)
            let result = await syntax.transientHighlightsWithStatus(for: snapshot)
            guard !Task.isCancelled else { return }
            highlights = (identity, result.spans)
        }
        .onDisappear { feedback.reset() }
    }

    private var languageLabel: String {
        if let language, !language.isEmpty { return language }
        return L10n.text("Plain text")
    }

    private func mermaidModePill(
        title: String, active: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? LoffoPalette.accent : MarkdownPreviewPalette.muted)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    active ? MarkdownPreviewPalette.paper : .clear,
                    in: RoundedRectangle(cornerRadius: 4)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
    }

    private var attributed: NSAttributedString {
        let isDark = colorScheme == .dark
        let value = NSMutableAttributedString(
            attributedString: MarkdownPreviewTypography.code.attributed(
                [.init(text: visibleText)], dark: isDark))
        for span in highlights?.key == identity ? highlights?.spans ?? [] : [] {
            guard span.range.location >= 0, span.range.length > 0, NSMaxRange(span.range) <= value.length
            else {
                continue
            }
            let color: UInt32 =
                if isDark {
                    switch span.kind {
                    case .keyword: 0xCF8EFF
                    case .string, .importPath: 0x7ED4A8
                    case .comment: 0x7B8594
                    case .number, .constant: 0xF0A66A
                    case .type, .functionCall, .constructor: 0x89C4F4
                    default: 0xD0D6E2
                    }
                } else {
                    switch span.kind {
                    case .keyword: 0x8952AA
                    case .string, .importPath: 0x42745C
                    case .comment: 0x828590
                    case .number, .constant: 0xA25B33
                    case .type, .functionCall, .constructor: 0x416C9B
                    default: 0x424654
                    }
                }
            value.addAttribute(
                .foregroundColor, value: MarkdownPreviewPalette.native(color), range: span.range)
        }
        return value
    }

    private static func suffix(_ language: String?) -> String? {
        guard let key = language?.split(whereSeparator: \.isWhitespace).first?.lowercased() else {
            return nil
        }
        return [
            "swift": "swift", "js": "js", "javascript": "js", "ts": "ts", "typescript": "ts",
            "tsx": "tsx", "jsx": "jsx", "rust": "rs", "rs": "rs", "python": "py", "py": "py",
            "go": "go", "java": "java", "json": "json", "jsonc": "jsonc", "yaml": "yaml", "yml": "yaml",
            "toml": "toml", "html": "html", "css": "css", "scss": "scss", "less": "less", "php": "php",
            "sh": "sh", "bash": "bash", "zsh": "zsh", "shell": "sh", "console": "sh",
            "dockerfile": "dockerfile", "docker": "dockerfile",
            "sql": "sql", "postgres": "sql", "postgresql": "sql", "mysql": "sql", "sqlite": "sql",
            "c": "c", "h": "h", "cpp": "cpp", "c++": "cpp", "cc": "cc", "cxx": "cxx", "objc": "m",
            "kotlin": "kt", "kt": "kt", "kts": "kts",
        ][key]
    }
}

/// Refinement identity includes the fence language: identical source can tokenize differently.
struct MarkdownCodeIdentity: Hashable {
    let text: String
    let language: String?
}
