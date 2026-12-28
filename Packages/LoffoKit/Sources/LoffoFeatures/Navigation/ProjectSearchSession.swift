import Foundation
import LoffoDomain

@MainActor public final class ProjectSearchSession: ObservableObject {
    @Published public var query = ""
    @Published public var pathFilter = ""
    @Published public var isCaseSensitive = false
    @Published public var isWholeWord = false
    @Published public var isRegex = false
    @Published public var showsPathFilter = false
    @Published public private(set) var results: ProjectSearchResults?
    @Published public private(set) var isSearching = false
    @Published public private(set) var error: String?

    private let searcher: any WorkspaceTextSearching
    private var worker: Task<Void, Never>?
    private var epoch = UUID()

    public init(searcher: any WorkspaceTextSearching) {
        self.searcher = searcher
    }

    public var currentQuery: ProjectSearchQuery {
        ProjectSearchQuery(
            text: query,
            isCaseSensitive: isCaseSensitive,
            isWholeWord: isWholeWord,
            isRegex: isRegex,
            pathFilter: showsPathFilter ? pathFilter : "")
    }

    public func clear() {
        worker?.cancel()
        worker = nil
        epoch = UUID()
        query = ""
        pathFilter = ""
        results = nil
        isSearching = false
        error = nil
    }

    public func cancelInFlight() {
        worker?.cancel()
        worker = nil
        epoch = UUID()
        isSearching = false
    }

    public func scheduleSearch(
        in root: URL?,
        paths: [String],
        expectedRootIdentity: WorkspaceRootIdentity?,
        immediate: Bool = false
    ) {
        worker?.cancel()
        let requestID = UUID()
        epoch = requestID
        let snapshotQuery = currentQuery
        guard let root, !snapshotQuery.text.isEmpty else {
            results = nil
            isSearching = false
            error = nil
            return
        }
        let searcher = self.searcher
        isSearching = true
        error = nil
        worker = Task { [weak self] in
            if !immediate {
                do {
                    try await Task.sleep(for: .milliseconds(160))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            do {
                let output = try await searcher.searchText(
                    snapshotQuery, in: root, paths: paths,
                    expectedRootIdentity: expectedRootIdentity)
                guard let self, !Task.isCancelled, self.epoch == requestID else { return }
                self.results = output
                self.isSearching = false
                self.error = nil
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.epoch == requestID else { return }
                self.results = nil
                self.isSearching = false
                self.error = error.localizedDescription
            }
        }
    }
}
