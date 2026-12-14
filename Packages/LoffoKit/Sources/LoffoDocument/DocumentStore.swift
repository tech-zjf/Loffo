import Foundation
import LoffoDomain
import LoffoProcessing
import OSLog

public actor DocumentStore {
    private let io: BoundedIO
    private let retainedBytes: RetainedByteLedger
    private var sequence: UInt64 = 0
    private struct Observation: Sendable {
        let snapshot: TextSnapshot
        let missingErrno: Int?
    }
    private struct Read {
        let id: UUID
        let task: Task<Void, Never>
        var subscribers: [UUID: CheckedContinuation<Observation, any Error>]
    }
    private enum Key: Hashable, Sendable {
        case absolute(URL)
        // A workspace can distinguish canonically equivalent names. Cache entries and
        // in-flight subscriptions must both follow the exact bytes passed to openat.
        case workspace(URL, Data, WorkspaceRootIdentity?)

        var url: URL {
            switch self {
            case .absolute(let url): return url
            case .workspace(let root, let path, _):
                return root.appendingPathComponent(String(decoding: path, as: UTF8.self))
            }
        }
    }
    private var cached: [Key: Observation] = [:]
    private var recency: [Key] = []
    private var cacheGeneration: UInt64 = 0
    private var inFlight: [Key: Read] = [:]
    var activeReadSubscribers: Int { inFlight.values.reduce(0) { $0 + $1.subscribers.count } }
    private let byteLimit = 2 * 1024 * 1024
    public init(io: BoundedIO, retainedBytes: RetainedByteLedger = RetainedByteLedger()) {
        self.io = io
        self.retainedBytes = retainedBytes
    }

    public func openRoot(at url: URL) async throws -> OpenedWorkspaceRoot {
        try await io.run {
            let root = url.resolvingSymlinksInPath()
            return OpenedWorkspaceRoot(url: root, identity: try StableFileReader.rootIdentity(at: root))
        }
    }

    public func rootIdentity(at root: URL) async throws -> WorkspaceRootIdentity {
        try await io.run { try StableFileReader.rootIdentity(at: root) }
    }

    public func readPreviewData(
        in root: URL, path: String, limit: Int,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> Data {
        try await io.run {
            try StableFileReader.read(
                in: root, path: path, limit: limit, expectedRootIdentity: expectedRootIdentity)
        }
    }

    public func discardCachedSnapshots() {
        cacheGeneration &+= 1
        cached.removeAll()
        recency.removeAll()
    }

    #if DEBUG
        public var diagnosticCachedBytes: Int {
            cached.values.reduce(0) { $0 + $1.snapshot.estimatedCacheBytes }
        }
        public var diagnosticRetainedBytes: Int { get async { await retainedBytes.estimatedBytes } }
        public var diagnosticRetainedLeaseCount: Int { get async { await retainedBytes.reservationCount } }
    #endif

    public func read(_ url: URL) async throws -> TextSnapshot {
        let observation = try await observe(.absolute(url))
        if let code = observation.missingErrno {
            throw NSError(domain: NSPOSIXErrorDomain, code: code)
        }
        return observation.snapshot
    }

    /// Only a comparison already identified as deleted may interpret a missing path as empty.
    public func readDeletedOrCurrent(_ url: URL) async throws -> TextSnapshot {
        try await observe(.absolute(url)).snapshot
    }

    public func read(in root: URL, path: String, allowMissing: Bool) async throws -> TextSnapshot {
        try await read(in: root, path: path, allowMissing: allowMissing, expectedRootIdentity: nil)
    }

    public func read(
        in root: URL, path: String, allowMissing: Bool,
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> TextSnapshot {
        let observation = try await workspaceObservation(in: root, path: path, identity: expectedRootIdentity)
        if !allowMissing, let code = observation.missingErrno {
            throw NSError(domain: NSPOSIXErrorDomain, code: code)
        }
        return observation.snapshot
    }

    /// A Git deletion can occupy a path that is now a directory, or a child of a new regular file.
    /// A present zero-byte file must still yield a snapshot.
    package func readIfPresent(in opened: OpenedWorkspaceRoot, path: String) async throws -> TextSnapshot? {
        let observation = try await workspaceObservation(
            in: opened.url, path: path, identity: opened.identity)
        return observation.missingErrno == nil ? observation.snapshot : nil
    }

    private func workspaceObservation(in root: URL, path: String, identity: WorkspaceRootIdentity?)
        async throws -> Observation
    {
        if let identity {
            try await io.run {
                try StableFileReader.validateRootIdentity(at: root, expected: identity)
            }
        }
        return try await observe(.workspace(root, Data(path.utf8), identity))
    }

    private func observe(_ key: Key) async throws -> Observation {
        try Task.checkCancellation()
        let subscriber = UUID()
        let result: Observation = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Observation, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if inFlight[key] != nil {
                    inFlight[key]?.subscribers[subscriber] = continuation
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            let observation = try await self.load(key)
                            self.finishRead(key: key, id: id, result: .success(observation))
                        } catch {
                            self.finishRead(key: key, id: id, result: .failure(error))
                        }
                    }
                    inFlight[key] = Read(id: id, task: task, subscribers: [subscriber: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelReadSubscriber(key: key, subscriber: subscriber) }
        }
        try Task.checkCancellation()
        return result
    }

    private func cancelReadSubscriber(key: Key, subscriber: UUID) {
        guard let continuation = inFlight[key]?.subscribers.removeValue(forKey: subscriber) else { return }
        continuation.resume(throwing: CancellationError())
        if inFlight[key]?.subscribers.isEmpty == true { inFlight.removeValue(forKey: key)?.task.cancel() }
    }

    private func finishRead(key: Key, id: UUID, result: Result<Observation, any Error>) {
        guard inFlight[key]?.id == id, let read = inFlight.removeValue(forKey: key) else { return }
        for subscriber in read.subscribers.values { subscriber.resume(with: result) }
    }

    private func load(_ key: Key) async throws -> Observation {
        let signposter = OSSignposter(subsystem: "app.loffo", category: "Document")
        let interval = signposter.beginInterval("snapshotRead")
        defer { signposter.endInterval("snapshotRead", interval) }
        let limit = byteLimit
        let generation = cacheGeneration
        // Reserve before allocating the bounded input Data. The estimate accounts for the input
        // byte limit and maximum line index; it is not a measurement of String or allocator overlap.
        let maximumIndexedBytes = TextLimits.maximumIndexedBytes(forUTF8ByteCount: limit)
        let lease = try await retainedBytes.retain(bytes: maximumIndexedBytes, category: .snapshot)
        try Task.checkCancellation()
        let (data, missingCode): (Data?, Int?) = try await io.run {
            do {
                switch key {
                case .absolute(let url): return (try StableFileReader.read(url, limit: limit), nil)
                case .workspace(let root, let path, let expectedRootIdentity):
                    return (
                        try StableFileReader.read(
                            in: root, path: String(decoding: path, as: UTF8.self), limit: limit,
                            expectedRootIdentity: expectedRootIdentity), nil
                    )
                }
            } catch {
                let failure = error as NSError
                guard failure.domain == NSPOSIXErrorDomain else { throw error }
                if failure.code == Int(ENOENT) { return (nil, failure.code) }
                if case .workspace = key, failure.code == Int(ENOTDIR) || failure.code == Int(EISDIR) {
                    return (nil, failure.code)
                }
                throw error
            }
        }
        if generation == cacheGeneration, let previous = cached[key], previous.missingErrno == missingCode,
            previous.snapshot.text.utf8.elementsEqual(data ?? Data())
        {
            recency.removeAll { $0 == key }
            recency.append(key)
            return previous
        }
        let content: SnapshotText
        if let data {
            try Task.checkCancellation()
            content = try TextLimits.decodeIndexed(data, retaining: lease)
            let actualBytes = data.count + (content.lineStarts?.count ?? 0) * MemoryLayout<Int>.stride
            try await retainedBytes.reconcile(lease, to: actualBytes)
        } else {
            content = SnapshotText("")
        }
        sequence += 1
        let observation = Observation(
            snapshot: TextSnapshot(url: key.url, version: sequence, content: content),
            missingErrno: missingCode)
        guard generation == cacheGeneration else { return observation }
        cached[key] = observation
        recency.removeAll { $0 == key }
        recency.append(key)
        while cached.values.reduce(0, { $0 + $1.snapshot.estimatedCacheBytes }) > 8 * 1024 * 1024
            || recency.count > 8
        {
            cached.removeValue(forKey: recency.removeFirst())
        }
        return observation
    }
}
