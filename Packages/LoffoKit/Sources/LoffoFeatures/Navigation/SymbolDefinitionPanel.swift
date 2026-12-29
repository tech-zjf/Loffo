import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

enum SymbolDefinitionResolver {
    static let maximumDefinitions = 32

    static func resolve(
        symbol: String,
        currentPath: String?,
        currentLine: Int?,
        currentPresentation: CodePresentation?,
        outlineCache: OutlineProjectionCache?,
        searcher: any WorkspaceTextSearching,
        root: URL,
        catalogPaths: [String],
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async -> [WorkspaceSymbolDefinition] {
        var candidatesByKey: [String: (def: WorkspaceSymbolDefinition, score: Int)] = [:]

        func record(_ def: WorkspaceSymbolDefinition, score: Int) {
            let key = "\(def.path):\(def.line)"
            if let existing = candidatesByKey[key], existing.score >= score {
                return
            }
            candidatesByKey[key] = (def, score)
        }

        // 1. Fast AST outline check on the active document (catches multi-line signatures accurately).
        if let currentPath, let currentPresentation, currentPresentation.diff == nil,
            let outlineCache
        {
            do {
                let outline = try await outlineCache.outline(for: currentPresentation, path: currentPath)
                for item in outline.symbols where matchesOutlineSymbolName(item.name, target: symbol) {
                    let oneBased = max(1, item.line + 1)
                    let preview = item.displayText
                    let kindLabel =
                        SymbolDeclarationMatcher.classifyDeclaration(
                            linePreview: preview, symbol: symbol, filePath: currentPath
                        )?.kindLabel ?? "symbol"
                    record(
                        WorkspaceSymbolDefinition(
                            path: currentPath,
                            line: oneBased,
                            symbolName: symbol,
                            kindLabel: kindLabel,
                            signaturePreview: preview),
                        score: 115)
                }
            } catch is CancellationError {
                return []
            } catch {
                // Outline grammar unavailable for this file type; continue with workspace search.
            }
        }

        // 2. Trigram-accelerated whole-word search across tracked workspace files.
        let query = ProjectSearchQuery(
            text: symbol,
            isCaseSensitive: true,
            isWholeWord: true)
        do {
            let results = try await searcher.searchText(
                query, in: root, paths: catalogPaths, expectedRootIdentity: expectedRootIdentity)
            for file in results.files {
                for match in file.matches {
                    guard
                        let classified = SymbolDeclarationMatcher.classifyDeclaration(
                            linePreview: match.preview,
                            symbol: symbol,
                            filePath: file.path)
                    else { continue }
                    let sameFileBonus = (file.path == currentPath) ? 8 : 0
                    let triagePenalty = ChangeTriageCategory.classify(path: file.path) == .tests ? -15 : 0
                    record(
                        WorkspaceSymbolDefinition(
                            path: file.path,
                            line: match.line,
                            symbolName: symbol,
                            kindLabel: classified.kindLabel,
                            signaturePreview: match.preview.trimmingCharacters(in: .whitespaces)),
                        score: classified.score + sameFileBonus + triagePenalty)
                }
            }
        } catch is CancellationError {
            return []
        } catch {
            // Search failed or exceeded budget; return any outline definitions collected above.
        }

        var all = Array(candidatesByKey.values)
        // Exclude the exact line clicked when at least one other declaration target exists.
        if all.count > 1, let currentPath, let currentLine {
            let withoutSelf = all.filter {
                !($0.def.path == currentPath && $0.def.line == currentLine)
            }
            if !withoutSelf.isEmpty {
                all = withoutSelf
            }
        }

        all.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.def.path != rhs.def.path { return lhs.def.path < rhs.def.path }
            return lhs.def.line < rhs.def.line
        }
        return Array(all.prefix(maximumDefinitions).map(\.def))
    }

    private static func matchesOutlineSymbolName(_ rawName: String, target: String) -> Bool {
        if rawName == target { return true }
        let base = rawName.split(whereSeparator: { $0 == "(" || $0 == ":" || $0 == "<" || $0.isWhitespace })
            .first.map(String.init)
        return base == target
    }
}

struct SymbolDefinitionsPanel: View {
    let symbol: String
    let definitions: [WorkspaceSymbolDefinition]
    let onSelect: (WorkspaceSymbolDefinition, Bool) -> Void
    let onDismiss: () -> Void

    @State private var selectedIndex = 0
    @State private var hoveredID: String?
    @FocusState private var panelFocused: Bool

    var body: some View {
        LoffoModalCard(width: 560, zIndex: 24, onDismiss: onDismiss) {
            VStack(spacing: 0) {
                header
                LoffoPalette.border.frame(height: 0.5)
                listBody
                LoffoPalette.border.frame(height: 0.5)
                footer
            }
            .focusable(true)
            .focused($panelFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) {
                stepSelection(1)
                return .handled
            }
            .onKeyPress(.upArrow) {
                stepSelection(-1)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { press in
                guard definitions.indices.contains(selectedIndex) else { return .ignored }
                onSelect(definitions[selectedIndex], press.modifiers.contains(.option))
                return .handled
            }
        }
        .task {
            await Task.yield()
            panelFocused = true
        }
        .accessibilityLabel(L10n.text("Symbol Definitions"))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "curlybraces.square")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LoffoPalette.accent)
            Text(L10n.format("Definitions of %@", symbol))
                .font(LoffoTypography.control)
                .foregroundStyle(LoffoPalette.text)
                .lineLimit(1)
            Text(verbatim: "\(definitions.count)")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(LoffoPalette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(LoffoPalette.selection, in: Capsule())
            Spacer()
            LoffoKeycapBadge("Esc")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var listBody: some View {
        ScrollViewReader { proxy in
            LoffoScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(definitions.enumerated()), id: \.element.id) { index, item in
                        definitionRow(item, index: index)
                            .id(item.id)
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 300)
            .onChange(of: selectedIndex) { _, idx in
                if definitions.indices.contains(idx) {
                    proxy.scrollTo(definitions[idx].id)
                }
            }
        }
    }

    private func definitionRow(_ item: WorkspaceSymbolDefinition, index: Int) -> some View {
        let highlighted = index == selectedIndex || hoveredID == item.id
        return Button {
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            onSelect(item, optionHeld)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: item.kindLabel)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(LoffoPalette.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(LoffoPalette.selection, in: RoundedRectangle(cornerRadius: 4))
                    Text(verbatim: (item.path as NSString).lastPathComponent)
                        .font(LoffoTypography.listEmphasis)
                        .foregroundStyle(LoffoPalette.text)
                        .lineLimit(1)
                    Text(verbatim: ":L\(item.line)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LoffoPalette.secondary)
                    Spacer(minLength: 8)
                    let dir = (item.path as NSString).deletingLastPathComponent
                    if !dir.isEmpty {
                        Text(verbatim: dir)
                            .font(LoffoTypography.metadata)
                            .foregroundStyle(LoffoPalette.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Text(verbatim: item.signaturePreview)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                highlighted ? LoffoPalette.selection : .clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .onHover { hovering in
            if hovering {
                hoveredID = item.id
                selectedIndex = index
            } else if hoveredID == item.id {
                hoveredID = nil
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(L10n.text("Return: Open definition"))
            Text(verbatim: "·")
            Text(L10n.text("⌥Return: Open to side"))
            Spacer()
        }
        .font(.system(size: 10))
        .foregroundStyle(LoffoPalette.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func stepSelection(_ delta: Int) {
        guard !definitions.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + definitions.count) % definitions.count
    }
}
