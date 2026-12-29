import LoffoDesignSystem
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import SwiftUI

struct QuickOpenPanel: View {
    @Binding var query: String
    let listing: FileListing?
    let navigationIndices: NavigationIndexStore
    let filesRevision: UUID
    let admission: WorkAdmission
    let onOpen: (String, UUID, Int?) -> Void
    let onDismiss: () -> Void

    init(
        query: Binding<String>, listing: FileListing?, navigationIndices: NavigationIndexStore,
        filesRevision: UUID, admission: WorkAdmission,
        onOpen: @escaping (String, UUID, Int?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self._query = query
        self.listing = listing
        self.navigationIndices = navigationIndices
        self.filesRevision = filesRevision
        self.admission = admission
        self.onOpen = onOpen
        self.onDismiss = onDismiss
    }

    init(
        query: Binding<String>, listing: FileListing?, navigationIndices: NavigationIndexStore,
        filesRevision: UUID, admission: WorkAdmission,
        onOpen: @escaping (String, UUID) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.init(
            query: query, listing: listing, navigationIndices: navigationIndices,
            filesRevision: filesRevision, admission: admission,
            onOpen: { path, rev, _ in onOpen(path, rev) },
            onDismiss: onDismiss)
    }

    @FocusState private var searchFocused: Bool
    @State private var selectedIndex = 0
    @State private var hoveredIndex: Int?
    @State private var submission: QuickOpenSearchRequest?
    @State private var tieHistory = QuickOpenTieHistory()

    @State private var indexed: (revision: UUID, outcome: Result<QuickOpenIndex, any Error>)?
    @State private var response:
        (request: QuickOpenSearchRequest, outcome: Result<QuickOpenSearchResults, any Error>)?

    private var index: QuickOpenIndex? {
        guard indexed?.revision == filesRevision, case .success(let index) = indexed?.outcome else {
            return nil
        }
        return index
    }

    static func splitQueryAndLine(_ raw: String) -> (fileQuery: String, line: Int?) {
        guard let colon = raw.lastIndex(of: ":"), colon > raw.startIndex else {
            return (raw, nil)
        }
        let suffix = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        // Support `file.swift:142` and `file.swift:L142` and `file.swift:142:8`
        let lineToken = suffix.split(separator: ":").first.map(String.init) ?? suffix
        let digits =
            (lineToken.hasPrefix("L") || lineToken.hasPrefix("l"))
            ? String(lineToken.dropFirst()) : lineToken
        if let line = Int(digits), line >= 1 {
            return (String(raw[..<colon]), line)
        }
        return (raw, nil)
    }

    private var parsedQuery: (fileQuery: String, line: Int?) {
        Self.splitQueryAndLine(query)
    }

    private var searchRequest: QuickOpenSearchRequest {
        QuickOpenSearchRequest(query: parsedQuery.fileQuery, revision: filesRevision, ready: index != nil)
    }

    private var result: QuickOpenSearchResults? {
        guard response?.request == searchRequest, case .success(let result) = response?.outcome else {
            return nil
        }
        return result
    }

    private var matches: [ProjectFile] { result?.files ?? [] }

    private var searchStatus: String {
        if parsedQuery.fileQuery.isEmpty { return L10n.text("Type to search files") }
        if indexed?.revision == filesRevision, case .failure(let error) = indexed?.outcome {
            return error.localizedDescription
        }
        if response?.request == searchRequest, case .failure(let error) = response?.outcome {
            return error.localizedDescription
        }
        return result == nil ? L10n.text("Updating") : L10n.text("No matching files")
    }

    private var selectedPath: String? {
        matches.indices.contains(selectedIndex) ? matches[selectedIndex].path : nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .loffoCursor(.arrow)
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 0) {
                searchField.padding(10)
                results
                    .loffoScrollCornerClearance(LoffoMetrics.cardRadius, edges: .bottom)
            }
            .frame(width: 560)
            .background(LoffoPalette.elevatedSurface)
            .background(LoffoCursorShield())
            .loffoCursor(.arrow)
            .clipShape(RoundedRectangle(cornerRadius: LoffoMetrics.cardRadius, style: .circular))
            .overlay {
                RoundedRectangle(cornerRadius: LoffoMetrics.cardRadius, style: .circular)
                    .strokeBorder(LoffoPalette.border.opacity(0.8), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.24), radius: 22, y: 8)
            .padding(.top, 12)
            .onTapGesture {}
        }
        .zIndex(20)
        .task {
            await Task.yield()
            searchFocused = true
        }
        .task(id: filesRevision) {
            guard !Task.isCancelled else { return }
            let revision = filesRevision
            indexed = nil
            tieHistory = QuickOpenTieHistory()
            do {
                let built: QuickOpenIndex
                if let listing {
                    built = try await navigationIndices.quickOpenIndex(for: listing)
                } else {
                    built = QuickOpenIndex(files: [])
                }
                guard !Task.isCancelled else { return }
                indexed = (revision, .success(built))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                indexed = (revision, .failure(error))
            }
        }
        .task(id: searchRequest) {
            guard !Task.isCancelled else { return }
            let request = searchRequest
            response = nil
            guard let index, !request.query.isEmpty else { return }
            do {
                let previousHistory = tieHistory
                let (found, updatedHistory) = try await admission.run(
                    memory: .estimate(index.searchWorkingBytes), urgency: .interactive
                ) {
                    var history = previousHistory
                    let result = index.search(request.query, reusing: &history)
                    return (result, history)
                }
                guard !Task.isCancelled else { return }
                tieHistory = updatedHistory
                response = (request, .success(found))
                if let submission, submission.hasSameInput(as: request),
                    parsedQuery.fileQuery.utf8.elementsEqual(request.query.utf8)
                {
                    self.submission = nil
                    if let exact = found.files.first(where: {
                        $0.path.utf8.elementsEqual(submission.query.utf8)
                    }) {
                        onOpen(exact.path, submission.revision, parsedQuery.line)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                response = (request, .failure(error))
            }
        }
        .onChange(of: searchRequest) { _, next in
            if let submission, !submission.hasSameInput(as: next) { self.submission = nil }
            selectedIndex = 0
            hoveredIndex = nil
        }
        .onExitCommand(perform: onDismiss)
        .accessibilityLabel(L10n.text("Quick Open"))
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(LoffoPalette.secondary)
            TextField(L10n.text("Search files by name"), text: $query)
                .font(LoffoTypography.body)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(openSelected)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1)
                    return .handled
                }
                .accessibilityLabel(L10n.text("Search files by name"))
            Text(L10n.text("Escape"))
                .font(.system(size: 9, weight: .medium, design: .rounded))
                .foregroundStyle(LoffoPalette.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(LoffoPalette.canvas, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).stroke(LoffoPalette.border, lineWidth: 1)
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            LoffoScrollView {
                LazyVStack(spacing: 2) {
                    if matches.isEmpty {
                        Text(searchStatus)
                            .font(LoffoTypography.metadata)
                            .foregroundStyle(LoffoPalette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(matches.indices, id: \.self) { index in
                            resultRow(matches[index].path, index: index)
                                .id(matches[index].path)
                        }
                    }
                    if result?.hasMore == true {
                        Text(L10n.text("Showing the top 200 matches. Refine your search."))
                            .font(.system(size: 10))
                            .foregroundStyle(LoffoPalette.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                }
            }
            .frame(maxHeight: 360)
            .onChange(of: matches.count) {
                selectedIndex = min(selectedIndex, max(0, matches.count - 1))
            }
            .onChange(of: selectedPath) { _, path in
                guard let path else { return }
                // Scroll in the selection update itself so rapid key repeats cannot cancel the
                // reveal work for the last selected row. Without an anchor, visible rows stay put.
                proxy.scrollTo(path)
            }
        }
    }

    private func rowBackground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected { return LoffoPalette.neutralSelection }
        if isHovered { return LoffoPalette.hoverSurface }
        return .clear
    }

    private func resultRow(_ path: String, index: Int) -> some View {
        Button {
            guard matches.indices.contains(index), matches[index].path == path else { return }
            onOpen(path, filesRevision, parsedQuery.line)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "doc")
                    .font(.system(size: 11))
                    .foregroundStyle(LoffoPalette.secondary)
                Text((path as NSString).lastPathComponent)
                    .font(LoffoTypography.listEmphasis)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text((path as NSString).deletingLastPathComponent)
                    .font(LoffoTypography.metadata)
                    .foregroundStyle(LoffoPalette.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                rowBackground(isSelected: index == selectedIndex, isHovered: index == hoveredIndex),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .loffoCursor(.pointingHand)
        .onHover { isHovering in
            if isHovering {
                hoveredIndex = index
            } else if hoveredIndex == index {
                hoveredIndex = nil
            }
        }
        .accessibilityLabel(path)
        .accessibilityValue(index == selectedIndex ? L10n.text("Selected") : L10n.text("Not selected"))
    }

    private func moveSelection(by amount: Int) {
        submission = nil
        guard !matches.isEmpty else { return }
        selectedIndex = (selectedIndex + amount + matches.count) % matches.count
    }

    private func openSelected() {
        if let selectedPath {
            onOpen(selectedPath, filesRevision, parsedQuery.line)
        } else if !parsedQuery.fileQuery.isEmpty && result == nil {
            // Return can arrive before the search completes. Only open an exact path the user typed.
            submission = searchRequest
        }
    }
}

private struct QuickOpenSearchRequest: Equatable {
    let query: String
    let revision: UUID
    let ready: Bool

    func hasSameInput(as other: Self) -> Bool {
        revision == other.revision && query.utf8.elementsEqual(other.query.utf8)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ready == rhs.ready && lhs.hasSameInput(as: rhs)
    }
}
