import Combine
import Foundation
import LoffoDomain

/// Versioned, atomic sandbox storage for per-workspace review notes under
/// `~/Library/Application Support/Loffo/review-notes-v1/`.
/// Writes execute on a dedicated serial background queue (never blocking `@MainActor`),
/// coordinate live updates across multiple windows viewing the same workspace, and never
/// write inside user repositories.
public final class ReviewNotesStore: Sendable {
    private struct Payload: Codable {
        static let currentSchema = 1
        let schemaVersion: Int
        let canonicalWorkspacePath: String
        let notes: [ReviewNote]
    }

    struct SyncEvent: Sendable {
        let canonicalWorkspacePath: String
        let notes: [ReviewNote]
        let originSessionID: UUID
    }

    public static let maximumPersistedNotes = 200
    private let directoryURL: URL?
    private let ioQueue = DispatchQueue(label: "app.loffo.review-notes-store", qos: .utility)

    @MainActor private var inMemoryCache: [String: [ReviewNote]] = [:]
    @MainActor private let syncSubject = PassthroughSubject<SyncEvent, Never>()

    public init(directoryURL: URL? = ReviewNotesStore.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    @MainActor var syncPublisher: AnyPublisher<SyncEvent, Never> {
        syncSubject.eraseToAnyPublisher()
    }

    public static func defaultDirectoryURL() -> URL? {
        guard
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory, in: .userDomainMask
            ).first
        else { return nil }
        return
            base
            .appendingPathComponent("Loffo", isDirectory: true)
            .appendingPathComponent("review-notes-v1", isDirectory: true)
    }

    public func load(forCanonicalWorkspacePath path: String) -> [ReviewNote] {
        ioQueue.sync {
            readFromDisk(forCanonicalWorkspacePath: path)
        }
    }

    @MainActor func loadCachedOrDisk(forCanonicalWorkspacePath path: String) -> [ReviewNote] {
        if let cached = inMemoryCache[path] {
            return cached
        }
        let loaded = load(forCanonicalWorkspacePath: path)
        inMemoryCache[path] = loaded
        return loaded
    }

    @MainActor func saveAsync(
        _ notes: [ReviewNote],
        forCanonicalWorkspacePath path: String,
        originSessionID: UUID,
        onError: @escaping @MainActor (String?) -> Void
    ) {
        let capped = Array(notes.prefix(Self.maximumPersistedNotes))
        inMemoryCache[path] = capped
        syncSubject.send(
            SyncEvent(
                canonicalWorkspacePath: path,
                notes: capped,
                originSessionID: originSessionID))
        ioQueue.async { [self] in
            let writeError = writeToDisk(capped, forCanonicalWorkspacePath: path)
            Task { @MainActor in
                onError(writeError)
            }
        }
    }

    /// Synchronous convenience wrapper primarily for direct store persistence tests.
    @discardableResult
    public func save(_ notes: [ReviewNote], forCanonicalWorkspacePath path: String) -> String? {
        let capped = Array(notes.prefix(Self.maximumPersistedNotes))
        return ioQueue.sync {
            writeToDisk(capped, forCanonicalWorkspacePath: path)
        }
    }

    /// Waits for any queued background writes to finish flushing to disk.
    public func flush() {
        ioQueue.sync {}
    }

    private func readFromDisk(forCanonicalWorkspacePath path: String) -> [ReviewNote] {
        guard let fileURL = storageFileURL(for: path) else { return [] }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL),
            let payload = try? JSONDecoder().decode(Payload.self, from: data),
            payload.schemaVersion == Payload.currentSchema,
            payload.canonicalWorkspacePath == path
        else {
            quarantineCorruptFile(at: fileURL)
            return []
        }
        return Array(payload.notes.prefix(Self.maximumPersistedNotes))
    }

    private func quarantineCorruptFile(at fileURL: URL) {
        let corruptURL = fileURL.appendingPathExtension("corrupt")
        do {
            if FileManager.default.fileExists(atPath: corruptURL.path) {
                try FileManager.default.removeItem(at: corruptURL)
            }
            try FileManager.default.moveItem(at: fileURL, to: corruptURL)
        } catch {
            // Best-effort quarantine; leave original untouched if filesystem denies move.
        }
    }

    private func writeToDisk(_ notes: [ReviewNote], forCanonicalWorkspacePath path: String) -> String? {
        guard let dir = directoryURL, let fileURL = storageFileURL(for: path) else { return nil }
        if notes.isEmpty {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    return L10n.text("Review notes could not be saved locally.")
                }
            }
            return nil
        }
        let payload = Payload(
            schemaVersion: Payload.currentSchema,
            canonicalWorkspacePath: path,
            notes: notes)
        do {
            let encoded = try JSONEncoder().encode(payload)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try encoded.write(to: fileURL, options: [.atomic])
            return nil
        } catch {
            return L10n.text("Review notes could not be saved locally.")
        }
    }

    private func storageFileURL(for canonicalPath: String) -> URL? {
        guard let directoryURL, !canonicalPath.isEmpty else { return nil }
        let digest = SHA256Hasher.hex(of: canonicalPath)
        return directoryURL.appendingPathComponent("\(digest).json", isDirectory: false)
    }
}

/// Per-workspace review notes queue for batching AI agent feedback.
/// Persists optionally to Loffo's Application Support sandbox while keeping repositories 100% read-only.
@MainActor public final class ReviewNotesSession: ObservableObject {
    public struct Draft: Equatable, Identifiable {
        public let id = UUID()
        public let path: String
        public let startLine: Int
        public let endLine: Int
        public let isDiff: Bool
        public let opensInComparison: Bool
        public let preferBefore: Bool
        public let codeExcerpt: String
        public var comment: String

        public init(
            path: String,
            startLine: Int,
            endLine: Int,
            isDiff: Bool,
            opensInComparison: Bool? = nil,
            preferBefore: Bool = false,
            codeExcerpt: String,
            comment: String = ""
        ) {
            self.path = path
            self.startLine = max(1, min(startLine, endLine))
            self.endLine = max(1, max(startLine, endLine))
            self.isDiff = isDiff
            self.opensInComparison = opensInComparison ?? isDiff
            self.preferBefore = preferBefore
            self.codeExcerpt = codeExcerpt
            self.comment = comment
        }

        public var locationLabel: String {
            AIContextFormatter.formatPathWithLines(path: path, startLine: startLine, endLine: endLine)
        }
    }

    @Published public private(set) var notes: [ReviewNote] = []
    @Published public var activeDraft: Draft?
    @Published public private(set) var persistenceError: String?

    private let sessionID = UUID()
    private let store: ReviewNotesStore?
    private var boundWorkspacePath: String?
    private var syncSubscription: AnyCancellable?

    public init(store: ReviewNotesStore? = nil) {
        self.store = store
        if let store {
            syncSubscription = store.syncPublisher.sink { [weak self] event in
                guard let self,
                    event.originSessionID != self.sessionID,
                    event.canonicalWorkspacePath == self.boundWorkspacePath
                else { return }
                self.notes = event.notes
                self.persistenceError = nil
            }
        }
    }

    public var isPersistedInSandbox: Bool {
        store != nil
    }

    public var unresolvedCount: Int {
        notes.reduce(0) { $0 + ($1.isResolved ? 0 : 1) }
    }

    public var resolvedCount: Int {
        notes.count - unresolvedCount
    }

    public func bindWorkspace(canonicalPath: String) {
        let normalized = URL(fileURLWithPath: canonicalPath).standardizedFileURL.path
        guard boundWorkspacePath != normalized else { return }
        boundWorkspacePath = normalized
        activeDraft = nil
        persistenceError = nil
        notes = store?.loadCachedOrDisk(forCanonicalWorkspacePath: normalized) ?? []
    }

    public func unbindWorkspace() {
        boundWorkspacePath = nil
        activeDraft = nil
        persistenceError = nil
        notes = []
    }

    public func beginDraft(
        path: String,
        startLine: Int,
        endLine: Int,
        isDiff: Bool,
        opensInComparison: Bool? = nil,
        preferBefore: Bool = false,
        codeExcerpt: String
    ) {
        activeDraft = Draft(
            path: path,
            startLine: startLine,
            endLine: endLine,
            isDiff: isDiff,
            opensInComparison: opensInComparison,
            preferBefore: preferBefore,
            codeExcerpt: codeExcerpt)
    }

    public func cancelDraft() {
        activeDraft = nil
    }

    @discardableResult
    public func commitDraft(_ commentText: String? = nil) -> ReviewNote? {
        guard let draft = activeDraft else { return nil }
        let finalComment = (commentText ?? draft.comment).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalComment.isEmpty else { return nil }
        let note = ReviewNote(
            path: draft.path,
            startLine: draft.startLine,
            endLine: draft.endLine,
            isDiff: draft.isDiff,
            opensInComparison: draft.opensInComparison,
            preferBefore: draft.preferBefore,
            codeExcerpt: draft.codeExcerpt,
            comment: finalComment)
        notes.append(note)
        activeDraft = nil
        persistIfBound()
        return note
    }

    public func toggleResolved(_ id: UUID) {
        guard let idx = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[idx].isResolved.toggle()
        persistIfBound()
    }

    public func clearResolved() {
        let beforeCount = notes.count
        notes.removeAll { $0.isResolved }
        if notes.count != beforeCount {
            persistIfBound()
        }
    }

    public func remove(_ id: UUID) {
        notes.removeAll { $0.id == id }
        persistIfBound()
    }

    public func clearAll() {
        notes.removeAll()
        activeDraft = nil
        persistIfBound()
    }

    public func markStale(forPath path: String) {
        var changed = false
        for idx in notes.indices
        where !notes[idx].isResolved
            && notes[idx].path.utf8.elementsEqual(path.utf8)
            && !notes[idx].isStale
        {
            notes[idx].isStale = true
            changed = true
        }
        if changed {
            objectWillChange.send()
            persistIfBound()
        }
    }

    public func annotatedLines(forPath path: String?) -> Set<Int> {
        guard let path else { return [] }
        var set = Set<Int>()
        for note in notes where !note.isResolved && note.path.utf8.elementsEqual(path.utf8) {
            let end = min(note.endLine, note.startLine + 200)
            for line in note.startLine...end {
                set.insert(line)
            }
        }
        return set
    }

    public func formattedPrompt(projectName: String?, branch: String?) -> String {
        AIContextFormatter.formatReviewNotesPrompt(notes, projectName: projectName, branch: branch)
    }

    private func persistIfBound() {
        guard let store, let boundWorkspacePath else { return }
        let targetPath = boundWorkspacePath
        store.saveAsync(notes, forCanonicalWorkspacePath: targetPath, originSessionID: sessionID) {
            [weak self] errorMessage in
            guard let self, self.boundWorkspacePath == targetPath else { return }
            self.persistenceError = errorMessage
        }
    }
}
