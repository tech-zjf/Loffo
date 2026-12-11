import Darwin
import Foundation
import LoffoDocument
import LoffoDomain
import LoffoProcessing
import os

public actor LocalWorkspace: WorkspaceReading {
    private enum ScanKind: Hashable { case files, changes, observationFiles }
    private enum GitMetadataPresence: Equatable { case present, absent, indeterminate }
    private enum GitListingFallback { case plainFolder, limitedFilesystem }
    private struct ScanKey: Hashable {
        let root: String
        let generation: UInt64
        let kind: ScanKind
    }
    private struct Scan {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<FileListing, any Error>]
    }
    private struct ObservationScan {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<[URL], any Error>]
    }
    private struct RevalidationScan {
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
    private let liveListings = LiveFileListings()
    private var observationScans: [ScanKey: ObservationScan] = [:]
    private var pendingRevalidations: [ScanKey: UUID] = [:]
    private var revalidations: [UUID: RevalidationScan] = [:]
    private var revalidationOwners: [UUID: UUID] = [:]
    private var videoLoaders: [UUID: VerifiedVideoAssetLoader] = [:]
    private var videoAssetReservations = 0
    var activeScanSubscribers: Int { scans.values.reduce(0) { $0 + $1.subscribers.count } }
    var activeObservationSubscribers: Int { observationScans.values.reduce(0) { $0 + $1.subscribers.count } }
    var activeRevalidationSubscribers: Int { revalidationOwners.count }
    private let io = BoundedIO()
    let documents: DocumentStore
    private let previewAdmission: WorkAdmission
    let git: GitRunner?
    private let environmentOverride: [String: String]?
    private let revalidationDelayNanoseconds: UInt64
    public init(
        gitExecutable: URL?,
        previewAdmission: WorkAdmission = WorkAdmission(
            maximumJobs: 1, maximumBytes: PDFPreviewLimits.maximumWorkingBytes),
        retainedBytes: RetainedByteLedger = RetainedByteLedger()
    ) {
        documents = DocumentStore(io: BoundedIO(), retainedBytes: retainedBytes)
        self.previewAdmission = previewAdmission
        git = gitExecutable.map(GitRunner.init)
        environmentOverride = nil
        revalidationDelayNanoseconds = 10_000_000
    }

    public init(
        gitCandidates: [URL], previewAdmission: WorkAdmission,
        retainedBytes: RetainedByteLedger = RetainedByteLedger()
    ) {
        documents = DocumentStore(io: BoundedIO(), retainedBytes: retainedBytes)
        self.previewAdmission = previewAdmission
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
        retainedBytes: RetainedByteLedger = RetainedByteLedger()
    ) {
        documents = DocumentStore(io: BoundedIO(), retainedBytes: retainedBytes)
        self.previewAdmission = previewAdmission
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

    private func sharedScan(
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

    public func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ImagePreview {
        try await imagePreview(
            in: root, path: path, expectedRootIdentity: expectedRootIdentity,
            decode: { data, isCancelled in
                try ImagePreviewDecoder.decode(data, isCancelled: isCancelled)
            })
    }

    func imagePreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?,
        decode: @escaping @Sendable (Data, @Sendable () -> Bool) throws -> ImagePreview
    ) async throws -> ImagePreview {
        let reservedBytes = ImagePreviewLimits.maximumFileBytes
        let permit = try await previewAdmission.acquire(bytes: reservedBytes)
        do {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try await documents.readPreviewData(
                    in: root, path: path, limit: ImagePreviewLimits.maximumFileBytes,
                    expectedRootIdentity: expectedRootIdentity)
            } catch let failure as WorkspaceFailure {
                if case .tooLarge = failure { throw ImagePreviewFailure.fileTooLarge }
                throw failure
            }
            try Task.checkCancellation()
            // Keep the admission lease until synchronous decoding really exits. Cancelling the
            // window task marks the bounded decoder but does not release capacity while its
            // synchronous ImageIO operation still retains the source bytes.
            let cancellation = OSAllocatedUnfairLock(initialState: false)
            let isCancelled: @Sendable () -> Bool = { cancellation.withLock { $0 } }
            let worker = Task.detached(priority: .userInitiated) { [io] in
                try await io.run { try decode(data, isCancelled) }
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                cancellation.withLock { $0 = true }
            }
            try Task.checkCancellation()
            let preview = try result.get()
            await permit.release()
            return preview
        } catch {
            await permit.release()
            throw error
        }
    }

    public func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> PDFPreview {
        try await pdfPreview(
            in: root, path: path, expectedRootIdentity: expectedRootIdentity,
            decode: PDFPreviewDecoder.decode)
    }

    func pdfPreview(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?,
        decode: @escaping @Sendable (Data) throws -> PDFPreview
    ) async throws -> PDFPreview {
        let reservedBytes = PDFPreviewLimits.maximumWorkingBytes
        let permit = try await previewAdmission.acquire(bytes: reservedBytes)
        do {
            try Task.checkCancellation()
            let data: Data
            do {
                data = try await documents.readPreviewData(
                    in: root, path: path, limit: PDFPreviewLimits.maximumFileBytes,
                    expectedRootIdentity: expectedRootIdentity)
            } catch let failure as WorkspaceFailure {
                if case .tooLarge = failure { throw PDFPreviewFailure.fileTooLarge }
                throw failure
            }
            try Task.checkCancellation()
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try decode(data)
            }
            let result = await withTaskCancellationHandler {
                await worker.result
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            let preview = try result.get()
            await permit.release()
            return preview
        } catch {
            await permit.release()
            throw error
        }
    }

    public func openVideoAsset(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VerifiedVideoAsset {
        let fileExtension = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard VerifiedVideoAssetLoader.supportedExtensions.contains(fileExtension) else {
            throw VideoPreviewFailure.unsupportedFormat
        }
        guard videoLoaders.count + videoAssetReservations < VideoPreviewLimits.maximumActiveSessions
        else { throw VideoPreviewFailure.tooManySessions }
        videoAssetReservations += 1
        defer { videoAssetReservations -= 1 }

        let lease = try await io.run {
            try VerifiedFileReadLease.open(
                in: root, path: path, expectedRootIdentity: expectedRootIdentity)
        }
        do {
            try Task.checkCancellation()
            let loader = try VerifiedVideoAssetLoader(
                lease: lease, fileExtension: fileExtension, io: io)
            videoLoaders[loader.id] = loader
            return VerifiedVideoAsset(id: loader.id, asset: loader.asset)
        } catch {
            lease.close()
            throw error
        }
    }

    public func releaseVideoAsset(_ id: UUID) async {
        guard let loader = videoLoaders.removeValue(forKey: id) else { return }
        await loader.invalidate()
    }

    public func discardCachedSnapshots() async { await documents.discardCachedSnapshots() }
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

    public func repositoryObservationRoots(in root: URL) async throws -> [URL] {
        // Opening a workspace is the recovery point after installing Git. Background scans
        // share the result and never repeat a failed capability probe on each file save.
        guard let git, try await git.isAvailable(recheckIfMissing: true) else { return [] }
        var roots: Set<URL> = []
        for (index, argument) in ["--absolute-git-dir", "--git-common-dir"].enumerated() {
            let result = try await git.run(["rev-parse", argument], at: root)
            if result.status != 0, index == 0 { return [] }
            guard result.status == 0, var path = String(data: result.data, encoding: .utf8),
                path.last == "\n"
            else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
            path.removeLast()
            guard !path.isEmpty else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            let metadataPath = path
            let resolved = try await io.run {
                let directory = URL(fileURLWithPath: root.path, isDirectory: true)
                return URL(fileURLWithPath: metadataPath, relativeTo: directory)
                    .standardizedFileURL.resolvingSymlinksInPath()
            }
            roots.insert(resolved)
        }
        return roots.sorted { $0.path < $1.path }
    }

    public func repositoryObservationFiles(in root: URL) async throws -> [URL] {
        try Task.checkCancellation()
        let path = root.standardizedFileURL.path
        let generation = scanGeneration(for: path)
        let key = ScanKey(root: path, generation: generation, kind: .observationFiles)
        let subscriber = UUID()
        let result: [URL] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<[URL], any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if observationScans[key] != nil {
                    observationScans[key]?.subscribers[subscriber] = continuation
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            let files = try await self.discoverObservationFiles(in: root)
                            self.finishObservationScan(key: key, id: id, result: .success(files))
                        } catch {
                            self.finishObservationScan(key: key, id: id, result: .failure(error))
                        }
                    }
                    observationScans[key] = ObservationScan(
                        id: id, task: task, subscribers: [subscriber: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelObservationSubscriber(key: key, subscriber: subscriber) }
        }
        try Task.checkCancellation()
        return result
    }

    public func revalidateRepositoryObservationFiles(in root: URL) async throws -> [URL] {
        try Task.checkCancellation()
        let path = root.standardizedFileURL.path
        let generation = scanGeneration(for: path)
        let key = ScanKey(root: path, generation: generation, kind: .observationFiles)
        let subscriber = UUID()
        let result: [URL] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<[URL], any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let id = pendingRevalidations[key], revalidations[id] != nil {
                    revalidations[id]?.subscribers[subscriber] = continuation
                    revalidationOwners[subscriber] = id
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            try await Task.sleep(nanoseconds: self.revalidationDelayNanoseconds)
                            self.startRevalidation(key: key, id: id)
                            let files = try await self.discoverObservationFiles(in: root)
                            self.finishRevalidation(id: id, result: .success(files))
                        } catch {
                            self.finishRevalidation(id: id, result: .failure(error))
                        }
                    }
                    pendingRevalidations[key] = id
                    revalidations[id] = RevalidationScan(
                        key: key, task: task, subscribers: [subscriber: continuation])
                    revalidationOwners[subscriber] = id
                }
            }
        } onCancel: {
            Task { await self.cancelRevalidationSubscriber(subscriber) }
        }
        try Task.checkCancellation()
        return result
    }

    private func startRevalidation(key: ScanKey, id: UUID) {
        if pendingRevalidations[key] == id { pendingRevalidations.removeValue(forKey: key) }
    }

    private func cancelRevalidationSubscriber(_ subscriber: UUID) {
        guard let id = revalidationOwners.removeValue(forKey: subscriber),
            let continuation = revalidations[id]?.subscribers.removeValue(forKey: subscriber)
        else { return }
        continuation.resume(throwing: CancellationError())
        if revalidations[id]?.subscribers.isEmpty == true, let scan = revalidations.removeValue(forKey: id) {
            if pendingRevalidations[scan.key] == id { pendingRevalidations.removeValue(forKey: scan.key) }
            scan.task.cancel()
        }
    }

    private func finishRevalidation(id: UUID, result: Result<[URL], any Error>) {
        guard let scan = revalidations.removeValue(forKey: id) else { return }
        if pendingRevalidations[scan.key] == id { pendingRevalidations.removeValue(forKey: scan.key) }
        for (subscriber, continuation) in scan.subscribers {
            revalidationOwners.removeValue(forKey: subscriber)
            continuation.resume(with: result)
        }
    }

    private func cancelObservationSubscriber(key: ScanKey, subscriber: UUID) {
        guard let continuation = observationScans[key]?.subscribers.removeValue(forKey: subscriber) else {
            return
        }
        continuation.resume(throwing: CancellationError())
        if observationScans[key]?.subscribers.isEmpty == true {
            observationScans.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func finishObservationScan(key: ScanKey, id: UUID, result: Result<[URL], any Error>) {
        guard observationScans[key]?.id == id, let scan = observationScans.removeValue(forKey: key) else {
            return
        }
        for subscriber in scan.subscribers.values { subscriber.resume(with: result) }
    }

    private func discoverObservationFiles(in root: URL) async throws -> [URL] {
        guard let git, try await git.isAvailable() else { return [] }
        let configured = try await git.run(
            ["config", "--null", "--path", "--get", "core.attributesFile"], at: root)
        guard configured.status == 0 || configured.status == 1 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        let top = try await git.run(["rev-parse", "--show-toplevel"], at: root)
        guard top.status == 0, var topPath = String(data: top.data, encoding: .utf8), topPath.last == "\n"
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        topPath.removeLast()
        let base = URL(fileURLWithPath: topPath, isDirectory: true)
        var files: Set<URL> = []
        // Only these ancestor files affect a nested project's paths. Watching the entire parent
        // worktree would fan out every sibling package save to all open project windows.
        var ancestor = root.standardizedFileURL
        let worktreePath = base.standardizedFileURL.path
        while ancestor.path != worktreePath,
            ancestor.path.hasPrefix(worktreePath == "/" ? "/" : worktreePath + "/")
        {
            ancestor.deleteLastPathComponent()
            files.insert(ancestor.appendingPathComponent(".gitattributes"))
            files.insert(ancestor.appendingPathComponent(".gitignore"))
        }
        if root.standardizedFileURL.path != worktreePath {
            files.insert(base.appendingPathComponent(".gitmodules"))
            files.insert(base.appendingPathComponent(".git"))
        }
        if configured.status == 0 {
            guard configured.data.last == 0,
                let path = String(data: configured.data.dropLast(), encoding: .utf8), !path.isEmpty
            else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
            files.insert(URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL)
        } else {
            let environment = environmentOverride ?? ProcessInfo.processInfo.environment
            if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
                let directory = URL(fileURLWithPath: xdg, relativeTo: base).standardizedFileURL
                files.insert(directory.appendingPathComponent("git/attributes"))
            } else if let home = environment["HOME"], !home.isEmpty {
                let directory = URL(fileURLWithPath: home, relativeTo: base).standardizedFileURL
                files.insert(directory.appendingPathComponent(".config/git/attributes"))
            }
        }
        let origins = try await git.run(
            ["config", "--null", "--show-origin", "--name-only", "--list"], at: root)
        guard origins.status == 0, origins.data.isEmpty || origins.data.last == 0 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        let fields = origins.data.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count % 2 == 1 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            guard let origin = String(data: fields[index], encoding: .utf8) else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            guard origin.hasPrefix("file:") else { continue }
            let source = URL(fileURLWithPath: String(origin.dropFirst(5)), relativeTo: base)
                .standardizedFileURL
            files.insert(source)
        }
        let includes = try await git.run(
            ["config", "--null", "--show-origin", "--get-regexp", "^include(if\\..*)?\\.path$"], at: root)
        guard includes.status == 0 || includes.status == 1,
            includes.data.isEmpty || includes.data.last == 0
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        let includeFields = includes.data.split(separator: 0, omittingEmptySubsequences: false)
        guard includeFields.count % 2 == 1 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        for index in stride(from: 0, to: includeFields.count - 1, by: 2) {
            guard let origin = String(data: includeFields[index], encoding: .utf8) else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            guard origin.hasPrefix("file:") else { continue }
            let source = URL(fileURLWithPath: String(origin.dropFirst(5)), relativeTo: base)
                .standardizedFileURL
            guard let entry = String(data: includeFields[index + 1], encoding: .utf8),
                let newline = entry.firstIndex(of: "\n")
            else { continue }
            let key = entry[..<newline].lowercased()
            guard key == "include.path" || (key.hasPrefix("includeif.") && key.hasSuffix(".path")) else {
                continue
            }
            let path = String(entry[entry.index(after: newline)...])
            let expanded = (path as NSString).expandingTildeInPath
            let included = URL(fileURLWithPath: expanded, relativeTo: source.deletingLastPathComponent())
                .standardizedFileURL
            files.insert(included)
        }
        let configuredFiles = files
        return try await io.run {
            var candidates: Set<URL> = []
            for file in configuredFiles { candidates.formUnion(try Self.observationCandidates(file)) }
            return try Array(Set(candidates.map { try Self.existingParentObservationTarget($0) }))
                .sorted { $0.path < $1.path }
        }
    }

    /// Preserve every link and its eventual target, including targets that do not yet exist.
    private static func observationCandidates(_ file: URL) throws -> Set<URL> {
        var current = file.standardizedFileURL
        var result: Set<URL> = [current]
        var visited: Set<String> = []
        for _ in 0..<40 {
            guard visited.insert(current.path).inserted else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            let components = Array(current.pathComponents.dropFirst())
            var prefix = URL(fileURLWithPath: "/", isDirectory: true)
            var followed = false
            for (index, component) in components.enumerated() {
                prefix.appendPathComponent(component)
                var info = stat()
                if lstat(prefix.path, &info) != 0 {
                    guard errno == ENOENT else {
                        throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
                    }
                    return result
                }
                guard info.st_mode & S_IFMT == S_IFLNK else { continue }
                result.insert(prefix)
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: prefix.path)
                var resolved = URL(
                    fileURLWithPath: destination, relativeTo: prefix.deletingLastPathComponent()
                )
                .absoluteURL
                for remaining in components.dropFirst(index + 1) { resolved.appendPathComponent(remaining) }
                // Foundation maps /private/var back to /var when standardizing that directory.
                // Normalize components lexically so the same system link is not followed forever.
                var normalized: [String] = []
                for part in resolved.path.unicodeScalars.split(separator: "/").map(String.init) {
                    if part == "." { continue }
                    if part == ".." {
                        if !normalized.isEmpty { normalized.removeLast() }
                    } else {
                        normalized.append(part)
                    }
                }
                current = URL(fileURLWithPath: "/" + normalized.joined(separator: "/"))
                result.insert(current)
                followed = true
                break
            }
            if !followed { return result }
        }
        throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
    }

    /// Watch the first missing component so later directory creation advances the subscription.
    private static func existingParentObservationTarget(_ file: URL) throws -> URL {
        var target = file
        while true {
            let parent = target.deletingLastPathComponent()
            var info = stat()
            if stat(parent.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
                }
                return target
            }
            guard errno == ENOENT, parent.path != target.path else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            target = parent
        }
    }

    public func files(in root: URL) async throws -> FileListing {
        try await sharedScan(root: root, kind: .files) { try await self.scanFiles(in: root) }
    }

    private func scanFiles(in root: URL) async throws -> FileListing {
        if let git {
            let isAvailable: Bool
            do {
                isAvailable = try await git.isAvailable()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return try await fallbackAfterGitProbeFailure(in: root)
            }
            if isAvailable {
                let result: CommandOutput
                do {
                    result = try await git.run(
                        ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."],
                        at: root)
                } catch is CancellationError { throw CancellationError() } catch {
                    return try await fallbackAfterGitListingFailure(in: root, git: git)
                }
                if result.status == 0 {
                    return GitPathListing.decode(result.data)
                }
                return try await fallbackAfterGitListingFailure(in: root, git: git)
            }
        }
        // A workspace with repository metadata cannot claim an ordinary, Git-aware listing.
        let hasPossibleRepository = try await readGitMetadataPresence(in: root) != .absent
        if hasPossibleRepository {
            return try await limitedFilesystemListing(in: root, issue: .gitUnavailable)
        }
        return try await io.runCancellable { isCancelled in
            try Self.enumerate(root, isCancelled: isCancelled)
        }
    }

    private func fallbackAfterGitProbeFailure(in root: URL) async throws -> FileListing {
        switch try await readGitMetadataPresence(in: root) {
        case .absent:
            return try await io.runCancellable { isCancelled in
                try Self.enumerate(root, isCancelled: isCancelled)
            }
        case .present, .indeterminate:
            return try await limitedFilesystemListing(in: root, issue: .gitListingFailed)
        }
    }

    private func fallbackAfterGitListingFailure(in root: URL, git: GitRunner) async throws
        -> FileListing
    {
        let fallback: GitListingFallback
        do {
            let repository = try await git.run(["rev-parse", "--is-inside-work-tree"], at: root)
            if repository.status == 0 {
                switch String(decoding: repository.data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                {
                case "true":
                    fallback = .limitedFilesystem
                case "false":
                    let metadata = try await readGitMetadataPresence(in: root)
                    fallback = metadata == .absent ? .plainFolder : .limitedFilesystem
                default:
                    fallback = .limitedFilesystem
                }
            } else {
                let metadata = try await readGitMetadataPresence(in: root)
                fallback = metadata == .absent ? .plainFolder : .limitedFilesystem
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            fallback = .limitedFilesystem
        }
        switch fallback {
        case .plainFolder:
            return try await io.runCancellable { isCancelled in
                try Self.enumerate(root, isCancelled: isCancelled)
            }
        case .limitedFilesystem:
            return try await limitedFilesystemListing(in: root, issue: .gitListingFailed)
        }
    }

    private func limitedFilesystemListing(in root: URL, issue: FileListingIssue) async throws -> FileListing {
        let listing = try await io.runCancellable { isCancelled in
            try Self.enumerate(root, isCancelled: isCancelled)
        }
        return FileListing(
            files: listing.files, isLimited: true, usesGitIgnore: false, issue: issue)
    }

    /// Ancestor metadata checks use filesystem syscalls, so keep them off the actor executor.
    private func readGitMetadataPresence(in root: URL) async throws -> GitMetadataPresence {
        try await io.run { Self.gitMetadataPresence(inAncestorsOf: root) }
    }

    private static func gitMetadataPresence(inAncestorsOf root: URL) -> GitMetadataPresence {
        let components = root.standardizedFileURL.pathComponents
        guard components.first == "/" else { return .indeterminate }
        for count in stride(from: components.count - 1, through: 0, by: -1) {
            let directory =
                count == 0
                ? "/"
                : "/"
                    + components.dropFirst().prefix(count).joined(
                        separator: "/")
            let metadataPath = directory == "/" ? "/.git" : directory + "/.git"
            var metadata = stat()
            if lstat(metadataPath, &metadata) == 0 { return .present }
            guard errno == ENOENT || errno == ENOTDIR else { return .indeterminate }
        }
        return .absent
    }

    public func baseline(in root: URL, path: String, workingText: String) async throws -> ComparisonInput {
        guard let git else {
            throw WorkspaceFailure.gitUnavailable
        }
        try await validateComparison(in: root, path: path)
        let commit = try await Self.headRevision(git, in: root)
        guard !workingText.utf8.contains(13) else {
            throw WorkspaceFailure.unsupportedComparison(
                "CRLF/CR comparison is not yet validated. Use Files to read this document.")
        }
        if commit.hasPrefix("unborn:") {
            return ComparisonInput(before: "", after: workingText, label: "Initial", revision: commit)
        }
        // ls-tree resolves an immutable blob ID without executing working-tree filters.
        let tree = try await git.run(["ls-tree", "-z", commit, "--", path], at: root)
        guard tree.status == 0 else {
            throw WorkspaceFailure.unavailable("The baseline tree is not available locally.")
        }
        guard let entry = GitPathListing.nulSeparatedRecords(in: tree.data).first else {
            return ComparisonInput(
                before: "", after: workingText, label: String(commit.prefix(7)), revision: commit)
        }
        guard let tab = entry.firstIndex(of: 9) else {
            throw WorkspaceFailure.unavailable("Git returned an invalid baseline tree entry.")
        }
        let metadata = String(decoding: entry[..<tab], as: UTF8.self).split(separator: " ")
        if metadata.count == 3, metadata[0] == "040000", metadata[1] == "tree" {
            // Git tracks the former directory's children. The new file has no previous blob.
            return ComparisonInput(
                before: "", after: workingText, label: String(commit.prefix(7)), revision: commit)
        }
        guard metadata.count == 3, metadata[1] == "blob", metadata[0] != "120000" else {
            throw WorkspaceFailure.binary
        }
        let object = String(metadata[2])
        let baseline = try await git.comparisonBlob(object, at: root)
        return ComparisonInput(
            baseline: baseline, after: workingText, label: String(commit.prefix(7)), revision: commit)
    }

    public func changes(in root: URL) async throws -> FileListing {
        try await sharedScan(root: root, kind: .changes) { try await self.scanChanges(in: root) }
    }

    private func scanChanges(in root: URL, inspectSubmodules: Bool = true) async throws -> FileListing {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        let commit = try await Self.headRevision(git, in: root)
        // Select only paths whose current attributes permit Git to inspect the worktree without
        // a filter. Detect omitted paths separately using metadata-only commands.
        let unborn = commit.hasPrefix("unborn:")
        async let index = git.listChanges(
            ["ls-files", "-z", "--format=%(objectmode) %(stage)%x09%(path)"], in: .readable, at: root)
        async let untrackedListing = git.listChanges(
            ["ls-files", "--others", "--exclude-standard", "-z"], in: .readable, at: root)
        async let filtered = git.listChanges(
            ["ls-files", "--cached", "--others", "--exclude-standard", "-z"], in: .filtered, at: root)
        var tracked: CommandOutput
        let missing: CommandOutput?
        if unborn {
            tracked = try await git.listChanges(["ls-files", "--stage", "-z"], in: .readable, at: root)
            missing = try await git.listChanges(["ls-files", "--deleted", "-z"], in: .readable, at: root)
        } else {
            tracked = try await git.compareWorktree(at: root, revision: commit)
            missing = nil
        }
        guard tracked.status == 0, missing?.status ?? 0 == 0 else {
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        let untracked = try await untrackedListing
        guard untracked.status == 0 else {
            throw WorkspaceFailure.unavailable("Untracked files could not be listed.")
        }
        let indexListing = try await index
        guard indexListing.status == 0 else {
            throw WorkspaceFailure.unavailable("Unmerged index entries could not be listed.")
        }
        let indexEntries = GitPathListing.indexEntries(indexListing.data)
        let excluded = try await filtered
        guard excluded.status == 0 else {
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        var excludesFilteredPaths = !excluded.data.isEmpty
        if !unborn && !excludesFilteredPaths {
            // A staged deletion may exist only in HEAD. This query never opens a worktree file.
            let deleted = try await git.listChanges(
                [
                    "diff-index", "--cached", "--quiet", "--no-ext-diff", "--no-textconv", "--no-renames",
                    commit,
                ],
                in: .filtered, at: root)
            guard deleted.status == 0 || deleted.status == 1 else {
                throw WorkspaceFailure.unavailable("Changed files could not be listed.")
            }
            excludesFilteredPaths = deleted.status == 1
        }
        var nestedIsLimited = !inspectSubmodules && !indexEntries.gitlinks.isEmpty
        if inspectSubmodules && !unborn && !indexEntries.gitlinks.isEmpty {
            let expanded = try await inspectGitlinks(indexEntries.gitlinks, in: root, tracked: tracked.data)
            tracked = CommandOutput(status: 0, data: expanded.data, error: "")
            nestedIsLimited = expanded.isLimited
        }
        let listing: FileListing
        if let missing {
            listing = GitPathListing.initial(
                cached: tracked.data, missing: missing.data, untracked: untracked.data,
                unmerged: indexEntries.unmerged)
        } else {
            listing = GitPathListing.changes(
                tracked: tracked.data, untracked: untracked.data, unmerged: indexEntries.unmerged)
        }
        let files = try await identifyIgnoredLocalCopies(in: listing.files, root: root, git: git)
        guard try await Self.headRevision(git, in: root) == commit else {
            throw WorkspaceFailure.unavailable("HEAD changed during the scan. Reload to retry.")
        }
        return FileListing(
            files: files,
            isLimited: listing.isLimited || indexEntries.isLimited || nestedIsLimited,
            usesGitIgnore: listing.usesGitIgnore,
            revision: commit, issue: excludesFilteredPaths ? .filteredPathsOmitted : nil)
    }

    /// A staged removal can leave a working copy that is now ignored. Ask about deleted paths only:
    /// walking every ignored dependency or build directory would overwhelm the ordinary change scan.
    private func identifyIgnoredLocalCopies(in files: [ProjectFile], root: URL, git: GitRunner) async throws
        -> [ProjectFile]
    {
        let deleted = files.filter { $0.changeKind == .deleted }
        guard !deleted.isEmpty else { return files }
        var copies: Set<Data> = []
        var paths = deleted[...]
        while !paths.isEmpty {
            var arguments = [
                "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--",
            ]
            var bytes = 0
            while let first = paths.first, bytes < 32 * 1_024 {
                arguments.append(first.path)
                bytes += first.path.utf8.count + 1
                paths = paths.dropFirst()
            }
            let ignored = try await git.run(arguments, at: root)
            guard ignored.status == 0 else {
                throw WorkspaceFailure.unavailable("Untracked files could not be listed.")
            }
            copies.formUnion(GitPathListing.nulSeparatedRecords(in: ignored.data))
        }
        guard !copies.isEmpty else { return files }
        return files.map { file in
            guard file.changeKind == .deleted, copies.contains(Data(file.path.utf8)) else { return file }
            return ProjectFile(
                path: file.path, changeKind: .indexDeleted, hasModeChange: file.hasModeChange,
                hasUnsupportedGitType: file.hasUnsupportedGitType)
        }
    }

    private func inspectGitlinks(_ gitlinks: [String], in root: URL, tracked: Data) async throws
        -> (data: Data, isLimited: Bool)
    {
        // Git's automatic dirtiness check runs status in the child repository, where the child
        // can select its own filter and helper configuration. Scan direct children with the same
        // bounded worktree reader. A deeper or larger set is reported as incomplete.
        let maximumDirectWorktrees = 8
        var isLimited = gitlinks.count > maximumDirectWorktrees
        var tracked = tracked
        let alreadyChanged = Set(
            GitPathListing.nulSeparatedRecords(in: tracked).dropFirst().enumerated().compactMap {
                $0.offset.isMultiple(of: 2) ? Data($0.element) : nil
            })
        for path in gitlinks.prefix(maximumDirectWorktrees) where !alreadyChanged.contains(Data(path.utf8)) {
            try Task.checkCancellation()
            let child = root.appendingPathComponent(path, isDirectory: true)
            let present = try await io.run {
                child.resolvingSymlinksInPath()
                    == root.resolvingSymlinksInPath().appendingPathComponent(path, isDirectory: true)
                    && FileManager.default.fileExists(atPath: child.appendingPathComponent(".git").path)
            }
            guard present else { continue }
            do {
                let changes = try await scanChanges(in: child, inspectSubmodules: false)
                isLimited = isLimited || changes.isLimited || changes.issue != nil
                if !changes.files.isEmpty {
                    tracked.append(contentsOf: ":160000 160000 0 0 M\0".utf8)
                    tracked.append(contentsOf: path.utf8)
                    tracked.append(0)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                isLimited = true
            }
        }
        return (tracked, isLimited)
    }

    static func headRevision(_ git: GitRunner, in root: URL) async throws -> String {
        let head = try await git.run(["rev-parse", "--verify", "HEAD^{commit}"], at: root)
        if head.status != 0 {
            let symbolic = try await git.run(["symbolic-ref", "--quiet", "HEAD"], at: root)
            guard symbolic.status == 0, var reference = String(data: symbolic.data, encoding: .utf8),
                reference.last == "\n"
            else { throw WorkspaceFailure.unavailable("No readable HEAD commit.") }
            reference.removeLast()
            guard RepositoryReferenceKind.localBranch.contains(reference) else {
                throw WorkspaceFailure.unavailable("No readable HEAD commit.")
            }
            let valid = try await git.run(["check-ref-format", reference], at: root)
            guard valid.status == 0 else { throw WorkspaceFailure.unavailable("No readable HEAD commit.") }
            let ref = try await git.run(["show-ref", "--verify", "--quiet", reference], at: root)
            guard ref.status == 1 else { throw WorkspaceFailure.unavailable("No readable HEAD commit.") }
            return "unborn:" + reference
        }
        let commit = String(decoding: head.data, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard commit.count == 40 || commit.count == 64, commit.allSatisfy(\.isHexDigit) else {
            throw WorkspaceFailure.unavailable("Git returned an invalid revision.")
        }
        return commit
    }

    public func history(in root: URL, path: String) async throws -> [FileCommit] {
        try await fileHistory(in: root, path: path).commits
    }

    public func fileHistory(in root: URL, path: String) async throws -> FileHistorySnapshot {
        guard let git else { return FileHistorySnapshot(commits: [], revision: nil) }
        let revision = try await Self.headRevision(git, in: root)
        if revision.hasPrefix("unborn:") { return FileHistorySnapshot(commits: [], revision: revision) }
        let result = try await git.run(
            ["log", "-3", "--format=%h%x00%ct%x00%s%x00", revision, "--", path], at: root)
        guard result.status == 0 else { throw WorkspaceFailure.unavailable("File history is unavailable.") }
        guard try await Self.headRevision(git, in: root) == revision else {
            throw WorkspaceFailure.unavailable("HEAD changed during the scan. Reload to retry.")
        }
        let fields = result.data.split(separator: 0, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }
        var commits: [FileCommit] = []
        // Git separates records with a newline after the trailing NUL. Empty output is valid history.
        var index = 0
        while index < fields.count {
            let id = fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty && index == fields.count - 1 { break }
            guard index + 2 < fields.count, let seconds = TimeInterval(fields[index + 1]), seconds.isFinite,
                !id.isEmpty, id.allSatisfy(\.isHexDigit)
            else { throw WorkspaceFailure.unavailable("Git returned an invalid history record.") }
            commits.append(
                FileCommit(
                    id: id, subject: fields[index + 2],
                    committedAt: Date(timeIntervalSince1970: seconds)))
            index += 3
        }
        return FileHistorySnapshot(commits: commits, revision: revision)
    }

    public func repositoryHistory(
        in root: URL, revision expectedRevision: String?, offset: Int, limit: Int
    ) async throws -> RepositoryHistoryPage {
        try await repositoryHistory(
            in: root, revision: expectedRevision, offset: offset, limit: limit,
            filter: RepositoryHistoryFilter())
    }

    public func repositoryHistory(
        in root: URL, revision expectedRevision: String?, offset: Int, limit: Int,
        filter: RepositoryHistoryFilter
    ) async throws -> RepositoryHistoryPage {
        guard let git else {
            return RepositoryHistoryPage(
                revision: nil, commits: [], nextOffset: offset, hasMore: false)
        }
        let pageOffset = min(max(offset, 0), RepositoryHistoryPage.maximumCommitCount)
        let pageLimit = min(max(limit, 1), 40)
        let head = try await Self.headRevision(git, in: root)
        let headCommit = head.hasPrefix("unborn:") ? nil : head
        let referenceSnapshot = try await Self.repositoryReferences(git, in: root)
        let location = try await git.run(
            ["rev-parse", "--path-format=absolute", "--git-path", "shallow"], at: root, limit: 8192)
        guard location.status == 0, location.data.last == 10,
            let path = String(data: location.data.dropLast(), encoding: .utf8), path.hasPrefix("/")
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        let shallowFile = URL(fileURLWithPath: path)
        let shallow = try await git.metadataStamp(at: shallowFile)
        let pageRevision = Self.historyRevision(
            head: head, references: referenceSnapshot, filter: filter, shallow: shallow)
        if let expectedRevision, expectedRevision != pageRevision {
            throw WorkspaceFailure.unavailable(
                "Repository history changed during the scan. Reload to retry.")
        }
        let remainingBudget = RepositoryHistoryPage.maximumCommitCount - pageOffset
        guard remainingBudget > 0 else {
            return RepositoryHistoryPage(
                revision: pageRevision, commits: [], nextOffset: pageOffset, hasMore: false,
                headCommit: headCommit)
        }
        let boundedPageLimit = min(pageLimit, remainingBudget)
        let upstreamName = referenceSnapshot.references.first { $0.matches(referenceSnapshot.headReference) }?
            .upstream
        let upstream = upstreamName.flatMap { name in referenceSnapshot.references.first { $0.matches(name) }
        }
        var tracking: RepositoryTracking?
        if pageOffset == 0, let headCommit, let upstream {
            if headCommit == upstream.targetCommit {
                tracking = RepositoryTracking(name: upstream.shortName, ahead: 0, behind: 0)
            } else {
                do {
                    let counts = try await git.run(
                        [
                            "rev-list", "--left-right", "--count", headCommit + "..." + upstream.targetCommit,
                            "--",
                        ],
                        at: root, limit: 256)
                    let values = String(decoding: counts.data, as: UTF8.self).split(whereSeparator: {
                        $0.isWhitespace
                    })
                    if counts.status == 0, values.count == 2, let ahead = Int(values[0]),
                        let behind = Int(values[1])
                    {
                        tracking = RepositoryTracking(name: upstream.shortName, ahead: ahead, behind: behind)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // History remains readable when a bounded upstream comparison times out.
                    tracking = nil
                }
            }
        }
        let selectedReferences: [RepositoryReference]
        if let referenceName = filter.referenceName {
            guard let reference = referenceSnapshot.references.first(where: { $0.matches(referenceName) }),
                filter.showsRemoteBranches || reference.kind != .remoteBranch
            else {
                throw WorkspaceFailure.unavailable("The selected Git reference is no longer available.")
            }
            selectedReferences = [reference]
        } else {
            selectedReferences = referenceSnapshot.references.filter {
                filter.showsRemoteBranches || $0.kind != .remoteBranch
            }
        }
        var targets = Set(selectedReferences.map(\.targetCommit))
        if filter.referenceName == nil, let headCommit { targets.insert(headCommit) }
        var revisions = targets.sorted()
        if let direction = filter.direction {
            guard let upstream, let headCommit else {
                throw WorkspaceFailure.unavailable("The selected Git reference is no longer available.")
            }
            revisions =
                direction == .incoming
                ? [upstream.targetCommit, "^" + headCommit] : [headCommit, "^" + upstream.targetCommit]
        }
        var data = Data()
        if !revisions.isEmpty {
            let output = try await git.run(
                [
                    "log", "--max-count=\(boundedPageLimit + 1)", "--skip=\(pageOffset)",
                    "--date-order", "--format=%H%x00%ct%x00%s%x00%an%x00%P%x00",
                ] + revisions + ["--"], at: root, limit: 128 * 1024)
            guard output.status == 0 else {
                throw WorkspaceFailure.unavailable("File history is unavailable.")
            }
            data = output.data
        }
        let updatedHead = try await Self.headRevision(git, in: root)
        let updatedReferences = try await Self.repositoryReferences(git, in: root)
        guard updatedHead == head,
            Self.historyRevision(
                head: updatedHead, references: updatedReferences, filter: filter,
                shallow: try await git.metadataStamp(at: shallowFile))
                == pageRevision
        else {
            throw WorkspaceFailure.unavailable(
                "Repository history changed during the scan. Reload to retry.")
        }
        let fields = data.split(separator: 0, omittingEmptySubsequences: false).map {
            String(decoding: $0, as: UTF8.self)
        }
        var commits: [FileCommit] = []
        var index = 0
        while index < fields.count {
            let id = fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty && index == fields.count - 1 { break }
            guard index + 4 < fields.count, let seconds = TimeInterval(fields[index + 1]), seconds.isFinite,
                id.count == 40 || id.count == 64, id.allSatisfy(\.isHexDigit)
            else { throw WorkspaceFailure.unavailable("Git returned an invalid history record.") }
            commits.append(
                FileCommit(
                    id: id, subject: fields[index + 2],
                    committedAt: Date(timeIntervalSince1970: seconds), author: fields[index + 3],
                    parents: fields[index + 4].split(separator: " ").map(String.init)))
            index += 5
        }
        let hasOlderCommits = commits.count > boundedPageLimit
        let isLimited =
            hasOlderCommits
            && pageOffset + boundedPageLimit >= RepositoryHistoryPage.maximumCommitCount
        let hasMore = hasOlderCommits && !isLimited
        if hasOlderCommits { commits.removeLast() }
        return RepositoryHistoryPage(
            revision: pageRevision, commits: commits, nextOffset: pageOffset + commits.count,
            hasMore: hasMore, isLimited: isLimited,
            headReference: referenceSnapshot.headReference,
            references: referenceSnapshot.references,
            referencesAreLimited: referenceSnapshot.isLimited,
            headCommit: headCommit, tracking: tracking)
    }

    private static func historyRevision(
        head: String,
        references: (headReference: String?, references: [RepositoryReference], isLimited: Bool),
        filter: RepositoryHistoryFilter, shallow: StagingSnapshot.IndexStamp?
    ) -> String {
        var hasher = Hasher()
        hasher.combine(head)
        hasher.combine(shallow)
        hasher.combine(references.headReference.map { Data($0.utf8) })
        hasher.combine(references.isLimited)
        hasher.combine(filter.direction)
        hasher.combine(filter.referenceName.map { Data($0.utf8) })
        hasher.combine(filter.showsRemoteBranches)
        for reference in references.references {
            hasher.combine(reference.id)
            hasher.combine(reference.targetCommit)
            hasher.combine(reference.kind.rawValue)
            hasher.combine(reference.upstream.map { Data($0.utf8) })
        }
        return "\(head):\(String(hasher.finalize(), radix: 16))"
    }

    private static func symbolicHeadReference(_ git: GitRunner, in root: URL) async throws -> String? {
        let output = try await git.run(["symbolic-ref", "--quiet", "HEAD"], at: root, limit: 4 * 1024)
        if output.status == 1 { return nil }
        guard output.status == 0,
            output.data.last == 10, let reference = String(data: output.data.dropLast(), encoding: .utf8),
            RepositoryReferenceKind.localBranch.contains(reference), reference.count <= 4_096
        else { throw WorkspaceFailure.unavailable("Git returned an invalid HEAD reference.") }
        return reference
    }

    private static func repositoryReferences(_ git: GitRunner, in root: URL) async throws -> (
        headReference: String?, references: [RepositoryReference], isLimited: Bool
    ) {
        let headReference = try await symbolicHeadReference(git, in: root)
        let maximum = RepositoryHistoryPage.maximumReferenceCount
        func read(_ names: [String], count: Int) async throws -> [Data] {
            let output = try await git.run(
                [
                    "for-each-ref", "--sort=refname", "--count=\(count)",
                    "--format=%(objectname)%00%(*objectname)%00%(refname)%00%(objecttype)%00%(*objecttype)%00%(upstream)",
                ]
                    + names, at: root, limit: 1024 * 1024)
            guard output.status == 0 else {
                throw WorkspaceFailure.unavailable("Git references could not be read.")
            }
            return output.data.split(separator: 10)
        }
        let lines = try await read(["refs/heads", "refs/remotes", "refs/tags"], count: maximum + 1)
        let isLimited = lines.count > maximum
        var references: [RepositoryReference] = []
        for line in lines.prefix(maximum) {
            try Task.checkCancellation()
            if let reference = try parseReference(line) { references.append(reference) }
        }
        if isLimited, let headReference {
            func resolve(_ name: String) async throws -> RepositoryReference? {
                if let retained = references.first(where: { $0.matches(name) }) { return retained }
                guard let line = try await read([name], count: 1).first,
                    let ref = try parseReference(line), ref.matches(name)
                else { return nil }
                return ref
            }
            if let current = try await resolve(headReference) {
                var pinned = [current]
                if let name = current.upstream, let upstream = try await resolve(name),
                    upstream.id != current.id
                {
                    pinned.append(upstream)
                }
                let ids = Set(pinned.map(\.id))
                // The first three labels on a commit are visible before the badge overflow.
                references =
                    pinned + references.filter { !ids.contains($0.id) }.prefix(maximum - pinned.count)
            }
        }
        let finalHead = try await symbolicHeadReference(git, in: root)
        guard finalHead.map({ Data($0.utf8) }) == headReference.map({ Data($0.utf8) }) else {
            throw WorkspaceFailure.unavailable("The current branch changed during the scan. Reload to retry.")
        }
        return (headReference, references, isLimited)
    }

    private static func parseReference(_ line: Data) throws -> RepositoryReference? {
        let fields = line.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count == 6 else {
            throw WorkspaceFailure.unavailable("Git returned an invalid reference record.")
        }
        let object = String(decoding: fields[0], as: UTF8.self)
        let peeledObject = String(decoding: fields[1], as: UTF8.self)
        guard let name = String(data: fields[2], encoding: .utf8),
            let upstreamName = String(data: fields[5], encoding: .utf8)
        else {
            throw WorkspaceFailure.unavailable("Git returned an invalid reference record.")
        }
        let objectType = String(decoding: fields[3], as: UTF8.self)
        let peeledType = String(decoding: fields[4], as: UTF8.self)
        let target: String
        if objectType == "commit" {
            target = object
        } else if objectType == "tag" && peeledType == "commit" {
            target = peeledObject
        } else {
            return nil
        }
        guard target.count == 40 || target.count == 64, target.allSatisfy(\.isHexDigit) else {
            throw WorkspaceFailure.unavailable("Git returned an invalid reference target.")
        }
        guard let kind = RepositoryReferenceKind.allCases.first(where: { $0.contains(name) }) else {
            throw WorkspaceFailure.unavailable("Git returned an unsupported reference name.")
        }
        let upstream = upstreamName.isEmpty ? nil : upstreamName
        return RepositoryReference(name: name, targetCommit: target, kind: kind, upstream: upstream)
    }

    public func branch(in root: URL) async throws -> String {
        guard let git else { return "Local folder" }
        let result = try await git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], at: root)
        if result.status == 1 { return "Detached HEAD" }
        guard result.status == 0 else {
            throw WorkspaceFailure.unavailable("The repository branch cannot be read.")
        }
        return String(decoding: result.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func validateComparison(in root: URL, path: String) async throws {
        guard let git else { throw WorkspaceFailure.gitUnavailable }
        try await git.validateAttributes(at: root, path: path, source: [])
    }

    public func validateComparisonRevision(in root: URL, path: String, revision: String) async throws -> Bool
    {
        guard let git else { return false }
        try await validateComparison(in: root, path: path)
        return try await Self.headRevision(git, in: root) == revision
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
