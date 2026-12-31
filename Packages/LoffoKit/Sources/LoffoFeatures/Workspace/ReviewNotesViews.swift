import AppKit
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import SwiftUI

private func splitLocationPath(_ relativePath: String) -> (filename: String, directory: String?) {
    let ns = relativePath as NSString
    let filename = ns.lastPathComponent
    let directory = ns.deletingLastPathComponent
    return (filename, directory.isEmpty ? nil : directory)
}

private func formattedLineRange(start: Int, end: Int) -> String {
    end > start ? "L\(start)–\(end)" : "L\(start)"
}

private func trimmedCodeExcerpt(_ raw: String, maxLines: Int) -> (text: String, remainingLines: Int)? {
    let lines =
        raw
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map(String.init)
    guard let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
        let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
    else { return nil }
    let activeLines = Array(lines[first...last])
    let sliced = Array(activeLines.prefix(maxLines))
    let remaining = max(0, activeLines.count - sliced.count)
    // Strip common leading indentation so quoted excerpts stay legible in narrow cards.
    let nonEmpty = sliced.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    let minIndent =
        nonEmpty.map { line in
            line.prefix { $0 == " " || $0 == "\t" }.count
        }.min() ?? 0
    let dedented = sliced.map { line -> String in
        guard minIndent > 0, line.count >= minIndent else { return line }
        return String(line.dropFirst(minIndent))
    }
    let joined = dedented.joined(separator: "\n")
    return joined.isEmpty ? nil : (joined, remaining)
}

struct ReviewNoteComposerModal: View {
    let draft: ReviewNotesSession.Draft
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var comment = ""
    @FocusState private var focused: Bool

    var body: some View {
        let split = splitLocationPath(draft.path)
        let rangeBadge = formattedLineRange(start: draft.startLine, end: draft.endLine)
        return LoffoModalCard(width: 480, zIndex: 24, onDismiss: onCancel) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(LoffoPalette.accent)
                    Text(L10n.text("Add Review Note"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(LoffoPalette.text)
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Text(verbatim: split.filename)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoffoPalette.text.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: rangeBadge)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(LoffoPalette.accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(
                                LoffoPalette.accentSubtle,
                                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                    }
                    .help(draft.locationLabel)
                }

                if let excerpt = trimmedCodeExcerpt(draft.codeExcerpt, maxLines: 4) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: excerpt.text)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LoffoPalette.secondary)
                            .lineLimit(4)
                            .lineSpacing(2)
                        if excerpt.remainingLines > 0 {
                            Text(verbatim: "… +\(excerpt.remainingLines)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(LoffoPalette.secondary.opacity(0.65))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .padding(.vertical, 8)
                    .background(
                        LoffoPalette.sidebarSurface,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(LoffoPalette.border)
                            .frame(width: 2.5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(LoffoPalette.border.opacity(0.75), lineWidth: 0.65)
                    }
                }

                TextField(
                    L10n.text("Describe what the AI agent should change…"),
                    text: $comment,
                    axis: .vertical
                )
                .lineLimit(3...6)
                .font(.system(size: 12.5))
                .textFieldStyle(.plain)
                .focused($focused)
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            focused ? LoffoPalette.accent.opacity(0.65) : LoffoPalette.border,
                            lineWidth: focused ? 1.1 : 0.85)
                }
                .onKeyPress(.return, phases: .down) { press in
                    if !press.modifiers.contains(.shift) {
                        submit()
                        return .handled
                    }
                    return .ignored
                }
                .accessibilityLabel(L10n.text("Review note comment"))

                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        LoffoKeycapBadge("↩")
                        Text(L10n.text("Save"))
                        Text(verbatim: "·")
                            .foregroundStyle(LoffoPalette.secondary.opacity(0.6))
                        LoffoKeycapBadge("⇧↩")
                        Text(L10n.text("Newline"))
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoffoPalette.secondary)
                    Spacer()
                    LoffoActionButton(
                        L10n.text("Cancel"), tone: .secondary, compact: true, action: onCancel)
                    LoffoActionButton(
                        L10n.text("Add Note"), tone: .primary, compact: true, action: submit
                    )
                    .disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
        }
        .task {
            comment = draft.comment
            await Task.yield()
            focused = true
        }
    }

    private func submit() {
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
    }
}

struct ReviewNotesPopover: View {
    @ObservedObject var session: ReviewNotesSession
    let projectName: String
    let branch: String
    let onJump: (ReviewNote) -> Void
    let onNewNote: () -> Void

    @StateObject private var copyFeedback = CopyPathFeedback(duration: .seconds(1.8))
    @State private var hoveredNoteID: UUID?
    @State private var hoveredDeleteID: UUID?
    @State private var hoveredResolveID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            hairline

            if session.notes.isEmpty {
                emptyState
            } else {
                LoffoScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(session.notes) { note in
                            noteCard(note)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 360)

                if let persistenceError = session.persistenceError {
                    hairline
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 10.5))
                        Text(verbatim: persistenceError)
                            .font(.system(size: 10.5))
                            .lineLimit(2)
                    }
                    .foregroundStyle(LoffoPalette.removed)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                hairline
                footer
            }
        }
        .frame(width: 396)
    }

    private var hairline: some View {
        Rectangle()
            .fill(LoffoPalette.border.opacity(0.75))
            .frame(height: 0.5)
    }

    private var header: some View {
        let unresolved = session.unresolvedCount
        let resolved = session.resolvedCount
        let countBadge =
            resolved > 0 ? "\(unresolved)/\(session.notes.count)" : "\(session.notes.count)"
        return HStack(spacing: 7) {
            Text(L10n.text("Review Notes"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LoffoPalette.text)
            if !session.notes.isEmpty {
                Text(verbatim: countBadge)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoffoPalette.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(LoffoPalette.toolbarControlFill, in: Capsule())
            }
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                LoffoIconButton(
                    systemImage: "plus",
                    label: L10n.text("Add Note"),
                    size: 24,
                    iconSize: 11.5,
                    action: onNewNote)
                if resolved > 0 && unresolved > 0 {
                    LoffoActionButton(L10n.text("Clear Resolved"), tone: .ghost, compact: true) {
                        session.clearResolved()
                    }
                }
                if unresolved > 0 {
                    LoffoActionButton(L10n.text("Clear All"), tone: .ghost, compact: true) {
                        session.clearAll()
                    }
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 40)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 12.5))
                    .foregroundStyle(LoffoPalette.secondary)
                Text(L10n.text("No review notes queued yet."))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(LoffoPalette.text)
            }
            Text(
                L10n.text(
                    "Select lines in any file or diff and press ⇧⌘N to queue feedback, then copy all notes as one structured prompt for your AI agent."
                )
            )
            .font(LoffoTypography.metadata)
            .foregroundStyle(LoffoPalette.secondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    private var footer: some View {
        let unresolved = session.unresolvedCount
        return HStack(spacing: 10) {
            if unresolved == 0 {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L10n.text("All Notes Resolved"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(LoffoPalette.added)
                Spacer()
                LoffoActionButton(
                    L10n.text("Clear Resolved"),
                    tone: .secondary,
                    compact: true
                ) {
                    session.clearResolved()
                }
            } else {
                Text(L10n.text("Click card to jump"))
                    .font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary.opacity(0.85))
                Spacer()
                LoffoActionButton(
                    copyFeedback.isCopied
                        ? L10n.text("Copied Prompt")
                        : L10n.format("Copy Prompt for AI (%ld)", unresolved),
                    icon: copyFeedback.isCopied ? "checkmark" : "doc.on.doc",
                    tone: .primary
                ) {
                    let prompt = session.formattedPrompt(projectName: projectName, branch: branch)
                    copyFeedback.copy(prompt) { value in
                        NSPasteboard.general.clearContents()
                        return NSPasteboard.general.setString(value, forType: .string)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func noteCard(_ note: ReviewNote) -> some View {
        let split = splitLocationPath(note.path)
        let rangeBadge = formattedLineRange(start: note.startLine, end: note.endLine)
        let excerpt = trimmedCodeExcerpt(note.codeExcerpt, maxLines: 2)
        let isHovered = hoveredNoteID == note.id
        let isDeleteHovered = hoveredDeleteID == note.id
        let isResolveHovered = hoveredResolveID == note.id
        let deleteIconColor: Color =
            if isDeleteHovered {
                LoffoPalette.removed
            } else if isHovered {
                LoffoPalette.secondary.opacity(0.9)
            } else {
                LoffoPalette.secondary.opacity(0.45)
            }
        let resolveIconColor: Color =
            if note.isResolved {
                LoffoPalette.added
            } else if isResolveHovered {
                LoffoPalette.added
            } else {
                LoffoPalette.secondary.opacity(0.75)
            }

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Button {
                    session.toggleResolved(note.id)
                } label: {
                    Image(systemName: note.isResolved ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(resolveIconColor)
                        .frame(width: 22, height: 22)
                        .background(
                            isResolveHovered ? LoffoPalette.addedSubtle : .clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .loffoCursor(.pointingHand)
                .onHover { inside in
                    if inside {
                        hoveredResolveID = note.id
                    } else if hoveredResolveID == note.id {
                        hoveredResolveID = nil
                    }
                }
                .help(
                    note.isResolved
                        ? L10n.text("Reopen review note")
                        : L10n.text("Mark note as resolved")
                )
                .accessibilityLabel(
                    note.isResolved
                        ? L10n.text("Reopen review note")
                        : L10n.text("Mark note as resolved")
                )

                Text(verbatim: split.filename)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(note.isResolved ? LoffoPalette.secondary : LoffoPalette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: rangeBadge)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(note.isResolved ? LoffoPalette.secondary : LoffoPalette.accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        note.isResolved
                            ? LoffoPalette.toolbarControlFill : LoffoPalette.accentSubtle,
                        in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                if note.isResolved {
                    Text(L10n.text("Resolved"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(LoffoPalette.added)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(LoffoPalette.addedSubtle, in: Capsule())
                } else if note.isStale {
                    Text(L10n.text("Updated"))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(LoffoPalette.modified)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(LoffoPalette.toolbarControlFill, in: Capsule())
                }
                Spacer(minLength: 4)
                Button {
                    session.remove(note.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(deleteIconColor)
                        .frame(width: 22, height: 22)
                        .background(
                            isDeleteHovered ? LoffoPalette.removed.opacity(0.10) : .clear,
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .loffoCursor(.pointingHand)
                .onHover { inside in
                    if inside {
                        hoveredDeleteID = note.id
                    } else if hoveredDeleteID == note.id {
                        hoveredDeleteID = nil
                    }
                }
                .help(L10n.text("Remove note"))
                .accessibilityLabel(L10n.text("Remove note"))
            }

            Text(verbatim: note.comment)
                .font(.system(size: 12.5))
                .foregroundStyle(
                    note.isResolved ? LoffoPalette.secondary : LoffoPalette.text
                )
                .strikethrough(note.isResolved, color: LoffoPalette.secondary.opacity(0.55))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)

            if let excerpt {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: excerpt.text)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LoffoPalette.secondary)
                        .lineLimit(2)
                        .lineSpacing(1.5)
                    if excerpt.remainingLines > 0 {
                        Text(verbatim: "… +\(excerpt.remainingLines)")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(LoffoPalette.secondary.opacity(0.65))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .background(
                    LoffoPalette.canvas,
                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                )
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(LoffoPalette.border)
                        .frame(width: 2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(LoffoPalette.border.opacity(0.6), lineWidth: 0.5)
                }
                .opacity(note.isResolved ? 0.62 : 1.0)
            }

            if let directory = split.directory {
                Text(verbatim: directory)
                    .font(.system(size: 10))
                    .foregroundStyle(LoffoPalette.secondary.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isHovered ? LoffoPalette.hoverSurface : LoffoPalette.sidebarSurface,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    LoffoPalette.border.opacity(isHovered ? 0.95 : 0.7),
                    lineWidth: 0.65)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .loffoCursor(.pointingHand)
        .onTapGesture { onJump(note) }
        .accessibilityAction(named: L10n.text("Click card to jump")) { onJump(note) }
        .onHover { inside in
            if inside {
                hoveredNoteID = note.id
            } else if hoveredNoteID == note.id {
                hoveredNoteID = nil
            }
        }
        .help(note.locationLabel)
    }
}
