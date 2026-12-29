import Foundation
import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import SwiftUI

@MainActor final class DocumentFindSession: ObservableObject {
    nonisolated static let maximumMatches = 20_000

    private struct NavigableStop: Equatable, Sendable {
        let side: CodeDiffSide?
        let indexInSide: Int
        let displayRow: Int
        let locationInSide: Int
    }

    @Published var isPresented = false
    @Published var query = ""
    @Published var isCaseSensitive = false
    @Published var isRegex = false
    @Published private(set) var matches: [NSRange] = []
    @Published private(set) var beforeMatches: [NSRange] = []
    @Published private(set) var afterMatches: [NSRange] = []
    @Published private(set) var totalNavigableCount = 0
    @Published private(set) var isLimited = false
    @Published private(set) var regexError: String?
    @Published private(set) var activeIndex: Int?
    @Published private(set) var contentID: UUID?
    @Published private(set) var scrollRevision = UUID()

    private var stops: [NavigableStop] = []
    private var isSideBySideSearch = false
    private var beforeScrollRevision = UUID()
    private var afterScrollRevision = UUID()
    private var searchTask: Task<Void, Never>?
    private var searchEpoch = UUID()

    var highlights: EditorFindHighlights? {
        guard isPresented, let contentID else { return nil }
        if isSideBySideSearch {
            guard !beforeMatches.isEmpty || !afterMatches.isEmpty else { return nil }
            let activeStop = activeIndex.flatMap { stops.indices.contains($0) ? stops[$0] : nil }
            let beforeActive = activeStop?.side == .before ? activeStop?.indexInSide : nil
            let afterActive = activeStop?.side == .after ? activeStop?.indexInSide : nil
            return EditorFindHighlights(
                contentID: contentID,
                unified: EditorSideFindHighlights(matches: [], activeIndex: nil),
                before: EditorSideFindHighlights(
                    matches: beforeMatches,
                    activeIndex: beforeActive,
                    scrollRevision: beforeScrollRevision),
                after: EditorSideFindHighlights(
                    matches: afterMatches,
                    activeIndex: afterActive,
                    scrollRevision: afterScrollRevision))
        }
        guard !matches.isEmpty else { return nil }
        return EditorFindHighlights(
            contentID: contentID,
            matches: matches,
            activeIndex: activeIndex,
            scrollRevision: scrollRevision)
    }

    func open(seeding seed: String? = nil) {
        if let seed, !seed.isEmpty, !seed.contains("\n"), seed.count <= 200 {
            query = seed
        }
        isPresented = true
    }

    func close() {
        searchTask?.cancel()
        searchTask = nil
        searchEpoch = UUID()
        isPresented = false
        matches = []
        beforeMatches = []
        afterMatches = []
        stops = []
        totalNavigableCount = 0
        isSideBySideSearch = false
        isLimited = false
        regexError = nil
        activeIndex = nil
    }

    func step(_ delta: Int) {
        let count = isSideBySideSearch ? stops.count : matches.count
        guard count > 0 else { return }
        let current = activeIndex ?? (delta >= 0 ? -1 : 0)
        let next = (current + delta % count + count) % count
        activeIndex = next
        if isSideBySideSearch, stops.indices.contains(next) {
            if stops[next].side == .before {
                beforeScrollRevision = UUID()
            } else {
                afterScrollRevision = UUID()
            }
        } else {
            scrollRevision = UUID()
        }
    }

    func updateSearch(
        presentation: CodePresentation?, admission: WorkAdmission, sideBySideActive: Bool = false
    ) {
        searchTask?.cancel()
        let epoch = UUID()
        searchEpoch = epoch
        guard isPresented, let presentation else {
            clearResults(keepingContentID: false)
            return
        }
        let targetID = presentation.readingContentID ?? presentation.id
        contentID = targetID
        let needle = query
        guard !needle.isEmpty else {
            clearResults(keepingContentID: true)
            return
        }
        let caseSensitive = isCaseSensitive
        let regex = isRegex

        if sideBySideActive, let sideBySide = presentation.sideBySide {
            let previousRow = activeIndex.flatMap { stops.indices.contains($0) ? stops[$0].displayRow : nil }
            let beforeColumn = sideBySide.before
            let afterColumn = sideBySide.after
            let estimatedCost = max(
                65_536, (beforeColumn.text.utf8.count + afterColumn.text.utf8.count) * 2)
            searchTask = Task { [weak self] in
                do {
                    let result = try await admission.run(
                        memory: .estimate(estimatedCost), urgency: .interactive
                    ) {
                        try Self.findSideBySideMatches(
                            before: beforeColumn, after: afterColumn,
                            query: needle, caseSensitive: caseSensitive, isRegex: regex)
                    }
                    guard let self, !Task.isCancelled, self.searchEpoch == epoch else { return }
                    self.isSideBySideSearch = true
                    self.regexError = result.regexError
                    self.beforeMatches = result.beforeRanges
                    self.afterMatches = result.afterRanges
                    self.stops = result.stops
                    self.matches = result.afterRanges
                    self.totalNavigableCount = result.stops.count
                    self.isLimited = result.isLimited
                    if result.stops.isEmpty {
                        self.activeIndex = nil
                    } else if let prevRow = previousRow,
                        let idx = result.stops.firstIndex(where: { $0.displayRow >= prevRow })
                    {
                        self.activeIndex = idx
                    } else {
                        self.activeIndex = 0
                    }
                    if let active = self.activeIndex, result.stops.indices.contains(active) {
                        if result.stops[active].side == .before {
                            self.beforeScrollRevision = UUID()
                        } else {
                            self.afterScrollRevision = UUID()
                        }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled, self.searchEpoch == epoch else { return }
                    self.clearResults(keepingContentID: true)
                }
            }
            return
        }

        let targetText = presentation.text
        let previousOffset =
            !isSideBySideSearch
            ? activeIndex.flatMap { matches.indices.contains($0) ? matches[$0].location : nil }
            : nil
        let estimatedCost = max(65_536, targetText.utf8.count * 2)
        searchTask = Task { [weak self] in
            do {
                let found = try await admission.run(
                    memory: .estimate(estimatedCost), urgency: .interactive
                ) {
                    try Self.findMatches(
                        in: targetText, query: needle,
                        caseSensitive: caseSensitive, isRegex: regex)
                }
                guard let self, !Task.isCancelled, self.searchEpoch == epoch else { return }
                self.isSideBySideSearch = false
                self.beforeMatches = []
                self.afterMatches = []
                self.stops = []
                self.regexError = found.regexError
                self.matches = found.ranges
                self.totalNavigableCount = found.ranges.count
                self.isLimited = found.isLimited
                if found.ranges.isEmpty {
                    self.activeIndex = nil
                } else if let prev = previousOffset,
                    let idx = found.ranges.firstIndex(where: { $0.location >= prev })
                {
                    self.activeIndex = idx
                } else {
                    self.activeIndex = 0
                }
                self.scrollRevision = UUID()
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.searchEpoch == epoch else { return }
                self.clearResults(keepingContentID: true)
            }
        }
    }

    private func clearResults(keepingContentID: Bool) {
        matches = []
        beforeMatches = []
        afterMatches = []
        stops = []
        totalNavigableCount = 0
        isSideBySideSearch = false
        isLimited = false
        regexError = nil
        activeIndex = nil
        if !keepingContentID { contentID = nil }
    }

    private struct SideBySideMatchOutput: Sendable {
        let beforeRanges: [NSRange]
        let afterRanges: [NSRange]
        let stops: [NavigableStop]
        let isLimited: Bool
        let regexError: String?
    }

    nonisolated private static func rowForOffset(_ offset: Int, starts: [Int]) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let mid = low + (high - low) / 2
            if starts[mid] <= offset { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    nonisolated private static func findSideBySideMatches(
        before: SideBySideColumn, after: SideBySideColumn,
        query: String, caseSensitive: Bool, isRegex: Bool
    ) throws -> SideBySideMatchOutput {
        let beforeOut = try findMatches(
            in: before.text, query: query, caseSensitive: caseSensitive, isRegex: isRegex)
        if let err = beforeOut.regexError {
            return SideBySideMatchOutput(
                beforeRanges: [], afterRanges: [], stops: [], isLimited: false, regexError: err)
        }
        try Task.checkCancellation()
        let afterOut = try findMatches(
            in: after.text, query: query, caseSensitive: caseSensitive, isRegex: isRegex)
        if let err = afterOut.regexError {
            return SideBySideMatchOutput(
                beforeRanges: [], afterRanges: [], stops: [], isLimited: false, regexError: err)
        }

        var afterRowsWithMatch = Set<Int>()
        var stops: [NavigableStop] = []
        stops.reserveCapacity(beforeOut.ranges.count + afterOut.ranges.count)

        for (idx, range) in afterOut.ranges.enumerated() {
            let row = rowForOffset(range.location, starts: after.lineStarts)
            afterRowsWithMatch.insert(row)
            stops.append(
                NavigableStop(
                    side: .after, indexInSide: idx, displayRow: row, locationInSide: range.location))
        }

        for (idx, range) in beforeOut.ranges.enumerated() {
            let row = rowForOffset(range.location, starts: before.lineStarts)
            let isRemovedRow =
                before.rows.indices.contains(row) && before.rows[row].line?.kind == .removed
            if isRemovedRow || !afterRowsWithMatch.contains(row) {
                stops.append(
                    NavigableStop(
                        side: .before, indexInSide: idx, displayRow: row, locationInSide: range.location))
            }
        }

        stops.sort { lhs, rhs in
            if lhs.displayRow != rhs.displayRow { return lhs.displayRow < rhs.displayRow }
            let lhsOrder = lhs.side == .before ? 0 : 1
            let rhsOrder = rhs.side == .before ? 0 : 1
            if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
            return lhs.locationInSide < rhs.locationInSide
        }

        let limited = beforeOut.isLimited || afterOut.isLimited || stops.count > maximumMatches
        let cappedStops = stops.count > maximumMatches ? Array(stops.prefix(maximumMatches)) : stops
        return SideBySideMatchOutput(
            beforeRanges: beforeOut.ranges,
            afterRanges: afterOut.ranges,
            stops: cappedStops,
            isLimited: limited,
            regexError: nil)
    }

    private struct MatchOutput: Sendable {
        let ranges: [NSRange]
        let isLimited: Bool
        let regexError: String?
    }

    nonisolated private static func findMatches(
        in text: String, query: String, caseSensitive: Bool, isRegex: Bool
    ) throws -> MatchOutput {
        let nsText = text as NSString
        let totalLength = nsText.length
        guard totalLength > 0, !query.isEmpty else {
            return MatchOutput(ranges: [], isLimited: false, regexError: nil)
        }
        var results: [NSRange] = []
        var limited = false

        if isRegex {
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            let expression: NSRegularExpression
            do {
                expression = try NSRegularExpression(pattern: query, options: options)
            } catch {
                return MatchOutput(ranges: [], isLimited: false, regexError: error.localizedDescription)
            }
            var step = 0
            var cancelled = false
            expression.enumerateMatches(
                in: text, options: [], range: NSRange(location: 0, length: totalLength)
            ) { result, _, stop in
                step += 1
                if step.isMultiple(of: 256), Task.isCancelled {
                    cancelled = true
                    stop.pointee = true
                    return
                }
                guard let range = result?.range, range.length > 0 else { return }
                if results.count >= maximumMatches {
                    limited = true
                    stop.pointee = true
                    return
                }
                results.append(range)
            }
            if cancelled { throw CancellationError() }
            return MatchOutput(ranges: results, isLimited: limited, regexError: nil)
        }

        let compareOptions: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var searchRange = NSRange(location: 0, length: totalLength)
        var checks = 0
        while searchRange.length > 0 {
            checks += 1
            if checks.isMultiple(of: 512) { try Task.checkCancellation() }
            let found = nsText.range(of: query, options: compareOptions, range: searchRange)
            guard found.location != NSNotFound, found.length > 0 else { break }
            if results.count >= maximumMatches {
                limited = true
                break
            }
            results.append(found)
            let nextStart = NSMaxRange(found)
            guard nextStart < totalLength else { break }
            searchRange = NSRange(location: nextStart, length: totalLength - nextStart)
        }
        return MatchOutput(ranges: results, isLimited: limited, regexError: nil)
    }
}

struct EditorFindBar: View {
    @ObservedObject var session: DocumentFindSession
    let onStep: (Int) -> Void
    let onClose: () -> Void
    @FocusState private var isFocused: Bool

    private var countLabel: String {
        if session.query.isEmpty { return "" }
        if session.regexError != nil { return L10n.text("Invalid regex") }
        let total = session.totalNavigableCount
        guard total > 0 else { return L10n.text("No matches") }
        let current = (session.activeIndex ?? 0) + 1
        return session.isLimited ? "\(current) / \(total)+" : "\(current) / \(total)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(LoffoPalette.secondary)

            TextField(L10n.text("Find in file"), text: $session.query)
                .font(LoffoTypography.listRow)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .frame(minWidth: 100, idealWidth: 176, maxWidth: 176)
                .onSubmit { onStep(1) }
                .onKeyPress(.return, phases: .down) { press in
                    onStep(press.modifiers.contains(.shift) ? -1 : 1)
                    return .handled
                }
                .accessibilityLabel(L10n.text("Find in file"))

            if !countLabel.isEmpty {
                Text(verbatim: countLabel)
                    .font(LoffoTypography.metadata)
                    .monospacedDigit()
                    .foregroundStyle(
                        session.regexError != nil || session.totalNavigableCount == 0
                            ? LoffoPalette.removed : LoffoPalette.secondary
                    )
                    .lineLimit(1)
            }

            togglePill(
                symbol: "Aa",
                isOn: session.isCaseSensitive,
                label: L10n.text("Match case")
            ) {
                session.isCaseSensitive.toggle()
            }

            togglePill(
                symbol: ".*",
                isOn: session.isRegex,
                label: L10n.text("Use regular expression")
            ) {
                session.isRegex.toggle()
            }

            Divider().frame(height: 14)

            Button {
                onStep(-1)
            } label: {
                Image(systemName: "chevron.up").font(.system(size: 10, weight: .medium))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.totalNavigableCount == 0)
            .loffoCursor(.pointingHand)
            .help(L10n.text("Previous match"))
            .accessibilityLabel(L10n.text("Previous match"))

            Button {
                onStep(1)
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.totalNavigableCount == 0)
            .loffoCursor(.pointingHand)
            .help(L10n.text("Next match"))
            .accessibilityLabel(L10n.text("Next match"))

            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .loffoCursor(.pointingHand)
            .help(L10n.text("Close Find"))
            .accessibilityLabel(L10n.text("Close Find"))
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(LoffoPalette.elevatedSurface, in: RoundedRectangle(cornerRadius: 9, style: .circular))
        .background(LoffoCursorShield())
        .loffoCursor(.arrow)
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .circular)
                .strokeBorder(LoffoPalette.border, lineWidth: 0.85)
        }
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        .onExitCommand(perform: onClose)
        .task {
            await Task.yield()
            isFocused = true
        }
    }

    private func togglePill(
        symbol: String, isOn: Bool, label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(verbatim: symbol)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(isOn ? LoffoPalette.accent : LoffoPalette.secondary)
                .frame(width: 24, height: 20)
                .background(
                    isOn ? LoffoPalette.selection : .clear,
                    in: RoundedRectangle(cornerRadius: 5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : [.isToggle])
    }
}
