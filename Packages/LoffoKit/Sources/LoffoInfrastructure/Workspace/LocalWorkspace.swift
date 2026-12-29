import Darwin
import Foundation
import LoffoDocument
import LoffoDomain
import LoffoProcessing
import os

public actor LocalWorkspace: WorkspaceReading {
    enum ScanKind: Hashable { case files, changes, observationFiles }
    enum GitMetadataPresence: Equatable { case present, absent, indeterminate }
    enum GitListingFallback { case plainFolder, limitedFilesystem }
    struct ScanKey: Hashable {
        let root: String
        let generation: UInt64
        let kind: ScanKind
    }
    private struct Scan {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<FileListing, any Error>]
    }
    struct ObservationScan {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<[URL], any Error>]
    }
    struct RevalidationScan {
        let key: ScanKey
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<[URL], any Error>]
    }
    private struct ScanGenerations {
        var next: UInt64 = 0
        var fallback: UInt64 = 0
        var roots: [String: UInt64] = [:]

        mutating func invalidate(_ root: String) {
            next &+= 1
            if roots[root] == nil && roots.count >= 512 {
                roots.removeAll()
                fallback = next
            }
            roots[root] = next
        }
    }
    private nonisolated let scanGenerations = OSAllocatedUnfairLock(initialState: ScanGenerations())
    private var scans: [ScanKey: Scan] = [:]
    let liveListings = LiveFileListings()
    var observationScans: [ScanKey: ObservationScan] = [:]
    var pendingRevalidations: [ScanKey: UUID] = [:]
    var revalidations: [UUID: RevalidationScan] = [:]
    var revalidationOwners: [UUID: UUID] = [:]
    var videoLoaders: [UUID: VerifiedVideoAssetLoader] = [:]
    var videoAssetReservations = 0
    var activeScanSubscribers: Int { scans.values.reduce(0) { $0 + $1.subscribers.count } }
    var activeObservationSubscribers: Int { observationScans.values.reduce(0) { $0 + $1.subscribers.count } }
    var activeRevalidationSubscribers: Int { revalidationOwners.count }
    let io = BoundedIO()
    let documents: DocumentStore
    let searchTrigrams: ProjectSearchTrigramCache
    let previewAdmission: WorkAdmission
    let processingAdmission: WorkAdmission
    let git: GitRunner?
    let environmentOverride: [String: String]?
    let revalidationDelayNanoseconds: UInt64
    public init(
        gitExecutable: URL?,
        previewAdmission: WorkAdmission = WorkAdmission(
            maximumJobs: 1, maximumBytes: PDFPreviewLimits.maximumWorkingBytes),
        processingAdmission: WorkAdmission = WorkAdmission(),
        retainedBytes: RetainedByteLedger = RetainedByteLedger()
    ) {
        documents = DocumentStore(io: BoundedIO(), retainedBytes: retainedBytes)
        searchTrigrams = ProjectSearchTrigramCache(retainedBytes: retainedBytes)
        self.previewAdmission = previewAdmission
        self.processingAdmission = processingAdmission
        git = gitExecutable.map(GitRunner.init)
        environmentOverride = nil
        revalidationDelayNanoseconds = 10_000_000
    }

    public init(
        gitCandidates: [URL], previewAdmission: WorkAdmission,
        processingAdmission: WorkAdmission = WorkAdmission(),
        retainedBytes: RetainedByteLedger = RetainedByteLedger()
    ) {
        documents = DocumentStore(io: BoundedIO(), retainedBytes: retainedBytes)
        searchTrigrams = ProjectSearchTrigramCache(retainedBytes: retainedBytes)
        self.previewAdmission = previewAdmission
        self.processingAdmission = processingAdmission
        git = gitCandidates.isEmpty ? nil : GitRunner(candidates: gitCandidates)
        environmentOverride = nil
        revalidationDelayNanoseconds = 10_000_000
    }
    init(
        gitExecutable: URL?, environment: [String: String],
        gitTimeoutNanoseconds: UInt64 = IsolatedGitProcess.defaultTimeoutNanoseconds,
        revalidationDelayNanoseconds: UInt64 = 10_000_000,
        previewAdmission: WorkAdmission = WorkAdmission(
            maximumJobs: 1, maximumBytes: PDFPreviewLimits.maximumWorkingBytes),
        processingAdmission: WorkAdmission = WorkAdmission(),
        retainedBytes: RetainedByteLedger = RetainedByteLedger()
    ) {
        documents = DocumentStore(io: BoundedIO(), retainedBytes: retainedBytes)
        searchTrigrams = ProjectSearchTrigramCache(retainedBytes: retainedBytes)
        self.previewAdmission = previewAdmission
        self.processingAdmission = processingAdmission
        git = gitExecutable.map {
            GitRunner(executable: $0, environment: environment, timeoutNanoseconds: gitTimeoutNanoseconds)
        }
        environmentOverride = environment
        self.revalidationDelayNanoseconds = revalidationDelayNanoseconds
    }

    public nonisolated func invalidateRepositoryScans(in root: URL) {
        let path = root.standardizedFileURL.path
        scanGenerations.withLock { $0.invalidate(path) }
    }

    nonisolated func scanGeneration(for path: String) -> UInt64 {
        scanGenerations.withLock { $0.roots[path] ?? $0.fallback }
    }

    nonisolated var scanGenerationEntryCount: Int { scanGenerations.withLock { $0.roots.count } }

    func sharedScan(
        root: URL, kind: ScanKind, operation: @escaping @Sendable () async throws -> FileListing
    ) async throws -> FileListing {
        try Task.checkCancellation()
        let path = root.standardizedFileURL.path
        let generation = scanGeneration(for: path)
        let key = ScanKey(root: path, generation: generation, kind: kind)
        let subscriber = UUID()
        let result: FileListing = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<FileListing, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if scans[key] != nil {
                    scans[key]?.subscribers[subscriber] = continuation
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            let listing = try await operation()
                            let value = try await self.liveListings.capture(
                                listing, root: key.root, changes: kind == .changes)
                            self.finishScan(key: key, id: id, result: .success(value))
                        } catch {
                            self.finishScan(key: key, id: id, result: .failure(error))
                        }
                    }
                    scans[key] = Scan(id: id, task: task, subscribers: [subscriber: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelScanSubscriber(key: key, subscriber: subscriber) }
        }
        try Task.checkCancellation()
        return result
    }

    private func cancelScanSubscriber(key: ScanKey, subscriber: UUID) {
        guard let continuation = scans[key]?.subscribers.removeValue(forKey: subscriber) else { return }
        continuation.resume(throwing: CancellationError())
        if scans[key]?.subscribers.isEmpty == true { scans.removeValue(forKey: key)?.task.cancel() }
    }

    private func finishScan(key: ScanKey, id: UUID, result: Result<FileListing, any Error>) {
        guard scans[key]?.id == id, let scan = scans.removeValue(forKey: key) else { return }
        for subscriber in scan.subscribers.values { subscriber.resume(with: result) }
    }

    public func read(_ url: URL) async throws -> TextSnapshot { try await documents.read(url) }
    public func readUserSelectedData(at url: URL, maximumBytes: Int) async throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        guard (0...TextLimits.bytes).contains(maximumBytes) else { throw WorkspaceFailure.tooLarge }
        let resolved = try await io.run { url.resolvingSymlinksInPath() }
        return try await documents.readPreviewData(
            in: resolved.deletingLastPathComponent(), path: resolved.lastPathComponent,
            limit: maximumBytes, expectedRootIdentity: nil)
    }

    public func discardCachedSnapshots() async {
        searchTrigrams.discardAll()
        await documents.discardCachedSnapshots()
    }
    #if DEBUG
        public var diagnosticCachedBytes: Int { get async { await documents.diagnosticCachedBytes } }
    #endif
    public func readDeletedOrCurrent(_ url: URL) async throws -> TextSnapshot {
        try await documents.readDeletedOrCurrent(url)
    }
    public func read(in root: URL, path: String, allowMissing: Bool) async throws -> TextSnapshot {
        try await documents.read(in: root, path: path, allowMissing: allowMissing)
    }

    public func openRoot(at url: URL) async throws -> OpenedWorkspaceRoot {
        try await documents.openRoot(at: url)
    }

    public func rootIdentity(at root: URL) async throws -> WorkspaceRootIdentity? {
        try await documents.rootIdentity(at: root)
    }

    public func read(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot {
        try await documents.read(
            in: root, path: path, allowMissing: allowMissing,
            expectedRootIdentity: expectedRootIdentity)
    }

    static func enumerate(
        _ root: URL, isCancelled: @Sendable () -> Bool = { false },
        maximumVisitedEntries: Int = 250_000, timeLimit: TimeInterval = 4
    ) throws -> FileListing {
        // Foundation may canonicalize /var to /private/var while enumerating.
        let root = root.resolvingSymlinksInPath()
        let excluded: Set<String> = [
            ".git", ".build", "node_modules", "DerivedData", ".next", "build", "dist",
        ]
        let rootProperties = try root.resourceValues(forKeys: [.isDirectoryKey])
        guard rootProperties.isDirectory == true else {
            throw WorkspaceFailure.unavailable("The folder cannot be read.")
        }
        var enumerationError: (any Error)?
        guard
            let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles],
                errorHandler: { _, error in
                    enumerationError = error
                    return false
                })
        else {
            throw WorkspaceFailure.unavailable("The folder cannot be read.")
        }
        var files: [ProjectFile] = []
        var visitedEntries = 0
        var reachedWorkLimit = false
        let startedAt = ProcessInfo.processInfo.systemUptime
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for case let url as URL in enumerator {
            visitedEntries += 1
            if visitedEntries == 1 || visitedEntries.isMultiple(of: 64) {
                if isCancelled() { throw CancellationError() }
            }
            if visitedEntries > maximumVisitedEntries
                || (visitedEntries.isMultiple(of: 128)
                    && ProcessInfo.processInfo.systemUptime - startedAt >= timeLimit)
            {
                reachedWorkLimit = true
                break
            }
            if excluded.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if properties.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            let canonicalPath = url.resolvingSymlinksInPath().path
            if properties.isRegularFile == true, canonicalPath.utf8.starts(with: prefix.utf8) {
                let suffix = canonicalPath.utf8.dropFirst(prefix.utf8.count)
                files.append(ProjectFile(path: String(decoding: suffix, as: UTF8.self)))
            }
            if files.count >= 20_000 {
                return FileListing(
                    files: files.sorted { $0.path < $1.path }, isLimited: true, usesGitIgnore: false)
            }
        }
        if let enumerationError { throw enumerationError }
        if isCancelled() { throw CancellationError() }
        let sortedFiles = files.sorted { $0.path < $1.path }
        if reachedWorkLimit {
            let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
            Logger(subsystem: "app.loffo", category: "Workspace").notice(
                "Filesystem listing reached its work budget: \(visitedEntries, privacy: .public) entries in \(elapsed, format: .fixed(precision: 2)) seconds."
            )
        }
        return FileListing(files: sortedFiles, isLimited: reachedWorkLimit, usesGitIgnore: false)
    }
}
