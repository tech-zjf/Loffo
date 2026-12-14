import AppKit

public enum CodeDiffSide: Sendable, Hashable {
    case before
    case after
}

/// Window-owned vertical viewport link; each editor keeps its independent horizontal offset.
@MainActor public final class LinkedEditorViewport {
    private weak var before: NSScrollView?
    private weak var after: NSScrollView?
    private var isSynchronizing = false

    // The first column to finish can receive user input while its peer is still laying out.
    private struct InitialPosition {
        let y: CGFloat
        let hasSourceLine: Bool
        let hadFocus: Bool
    }
    private var awaitingPair = false
    private var initial: [CodeDiffSide: InitialPosition] = [:]

    public init() {}

    func attach(_ scroll: NSScrollView, side: CodeDiffSide, restoresPosition: Bool = false) {
        if restoresPosition {
            awaitingPair = true
            initial[side] = nil
        }
        switch side {
        case .before: before = scroll
        case .after: after = scroll
        }
        synchronize(from: scroll, side: side)
    }

    func didPresent(side: CodeDiffSide, hasSourceLine: Bool, hadFocus: Bool) {
        guard awaitingPair, let scroll = side == .before ? before : after else { return }
        initial[side] = InitialPosition(
            y: scroll.contentView.bounds.minY, hasSourceLine: hasSourceLine, hadFocus: hadFocus)
        guard let left = initial[.before], let right = initial[.after], let before, let after else { return }

        // A blank alignment row can map to a different line after a preceding insertion.
        // Use the real line, preferring the focused text when both columns have a real line.
        let source: CodeDiffSide
        if left.y != before.contentView.bounds.minY {
            source = .before
        } else if right.y != after.contentView.bounds.minY {
            source = .after
        } else if left.hasSourceLine != right.hasSourceLine {
            source = left.hasSourceLine ? .before : .after
        } else {
            source = left.hadFocus && !right.hadFocus ? .before : .after
        }
        awaitingPair = false
        initial.removeAll()
        synchronize(from: source == .before ? before : after, side: source)
    }

    func synchronize(from source: NSScrollView, side: CodeDiffSide) {
        guard !awaitingPair, !isSynchronizing else { return }
        let target: NSScrollView?
        switch side {
        case .before: target = after
        case .after: target = before
        }
        guard let target, target !== source else { return }
        isSynchronizing = true
        defer { isSynchronizing = false }
        var origin = target.contentView.bounds.origin
        origin.y = source.contentView.bounds.minY
        EditorSurface.scrollDocument(in: target, to: origin)
    }
}
