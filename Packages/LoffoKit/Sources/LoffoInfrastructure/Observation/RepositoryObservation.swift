import CoreServices
import Foundation
import LoffoDomain

/// Owns a recursive FSEvents stream for one repository root.
@MainActor final class RepositoryObservation {
    typealias StreamSetup = @Sendable (URL, RepositoryEventRelay) -> StartedStream
    private nonisolated static let eventQueue = DispatchQueue(
        label: "app.loffo.repository-events", qos: .utility)

    var listeners: [UUID: @MainActor @Sendable (WorkspaceChange) -> Void] = [:]
    var statusListeners: [UUID: @MainActor @Sendable () -> Void] = [:]
    private let root: URL
    private let streamSetup: StreamSetup
    private var stream: FSEventStreamRef?
    private var eventRelay: RepositoryEventRelay?
    private var startTask: Task<Void, Never>?
    var startToken = UUID()
    private var rootChanged = false
    private var stopped = false

    var isActive: Bool { stream != nil && !rootChanged }
    var isStarting: Bool { startTask != nil }

    init(root: URL) {
        self.root = root
        streamSetup = Self.createStream
    }

    init(root: URL, streamSetup: @escaping StreamSetup) {
        self.root = root
        self.streamSetup = streamSetup
    }

    func startIfNeeded() async {
        guard !isActive else { return }
        guard startTask == nil else { return }

        if stream != nil { stop() }
        stopped = false
        rootChanged = false
        let token = UUID()
        startToken = token
        let root = root
        let relay = RepositoryEventRelay(owner: self, token: token)
        eventRelay = relay
        let setup = streamSetup
        let task = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { setup(root, relay) }.value
            Self.finishStarting(result, owner: self, token: token)
        }
        startTask = task
        // FSEventStreamCreate can block in the system while resolving parent directories.
        // Keep workspace opening independent from that setup; callers can render the initial
        // file tree while the lease remains inactive, and the model retries/refreshes once ready.
    }

    func waitForPendingSetup() async { await startTask?.value }

    static func finishStarting(_ result: StartedStream, owner: RepositoryObservation?, token: UUID) {
        guard let owner else {
            result.stop()
            return
        }
        owner.install(result, token: token)
    }

    private func install(_ result: StartedStream, token: UUID) {
        guard token == startToken, !stopped else {
            result.stop()
            return
        }
        guard result.started, let stream = result.stream else {
            startTask = nil
            eventRelay = nil
            result.stop()
            notifyStatusListeners()
            return
        }
        self.stream = stream
        startTask = nil
        notifyStatusListeners()
    }

    fileprivate func received(_ change: WorkspaceChange, rootChanged: Bool, token: UUID) {
        guard !stopped, token == startToken else { return }
        if rootChanged {
            self.rootChanged = true
            notifyStatusListeners()
        }
        for listener in Array(listeners.values) { listener(change) }
    }

    private func notifyStatusListeners() {
        for listener in Array(statusListeners.values) { listener() }
    }

    func stop() {
        let wasActive = isActive
        stopped = true
        startToken = UUID()
        startTask?.cancel()
        startTask = nil
        rootChanged = false
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        eventRelay = nil
        if wasActive { notifyStatusListeners() }
    }

    private static nonisolated func createStream(
        root: URL, relay: RepositoryEventRelay
    ) -> StartedStream {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return StartedStream(stream: nil, started: false) }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(relay).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                return UnsafeRawPointer(
                    Unmanaged<RepositoryEventRelay>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                guard let info else { return }
                Unmanaged<RepositoryEventRelay>.fromOpaque(info).release()
            },
            copyDescription: nil)
        // Replay changes between choosing the cursor and registering the stream; the caller scans
        // immediately after installation, and replayed events invalidate any snapshot they race.
        let sinceWhen = FSEventsGetCurrentEventId()
        guard
            let stream = FSEventStreamCreate(
                nil,
                { _, context, count, eventPaths, flags, _ in
                    guard let context else { return }
                    let owner = Unmanaged<RepositoryEventRelay>.fromOpaque(context)
                        .takeUnretainedValue()
                    let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as NSArray
                    guard let batch = RepositoryObservation.classify(paths: paths, flags: flags, count: count)
                    else { return }
                    let rootChanged = (0..<count).contains {
                        flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
                    }
                    owner.submit(batch, rootChanged: rootChanged)
                }, &context, [root.path] as CFArray, sinceWhen, 0.25,
                FSEventStreamCreateFlags(
                    kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents
                        | kFSEventStreamCreateFlagUseCFTypes))
        else { return StartedStream(stream: nil, started: false) }

        FSEventStreamSetDispatchQueue(stream, Self.eventQueue)
        return StartedStream(stream: stream, started: FSEventStreamStart(stream))
    }

    nonisolated static func classify(
        paths: NSArray, flags: UnsafePointer<FSEventStreamEventFlags>, count: Int
    ) -> WorkspaceChange? {
        guard count > 0, count <= 512, paths.count == count else { return .rescan }
        let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
        let file = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile)
        let structural = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemInodeMetaMod
                | kFSEventStreamEventFlagItemFinderInfoMod | kFSEventStreamEventFlagItemChangeOwner
                | kFSEventStreamEventFlagItemXattrMod)
        let allowed = modified | file | structural
        var hasStructure = false
        var urls: [URL] = []
        for index in 0..<count {
            let value = flags[index]
            // FSEvents includes this cursor marker when replay reaches live events. Its path
            // has no filesystem meaning. A dropped-event or root-change flag still forces a rescan.
            if value == FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) { continue }
            guard value & (modified | structural) != 0, value & file != 0, value & ~allowed == 0,
                let path = paths[index] as? String, path.hasPrefix("/")
            else { return .rescan }
            hasStructure = hasStructure || value & structural != 0
            urls.append(URL(fileURLWithPath: path).standardizedFileURL)
        }
        guard !urls.isEmpty else { return nil }
        return hasStructure ? .fileStructure(urls) : .fileContents(urls)
    }
}
/// Coalesces event batches and bounds main-actor delivery to one pending task per repository root.
final class RepositoryEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    @MainActor private weak var owner: RepositoryObservation?
    private let token: UUID
    private var paths: Set<URL> = []
    private var requiresRescan = false
    private var hasStructure = false
    private var rootChanged = false
    private var isScheduled = false

    @MainActor init(owner: RepositoryObservation, token: UUID) {
        self.owner = owner
        self.token = token
    }

    func submit(_ change: WorkspaceChange, rootChanged: Bool) {
        let shouldSchedule = lock.withLock {
            if !requiresRescan {
                switch change {
                case .rescan:
                    paths.removeAll(keepingCapacity: false)
                    requiresRescan = true
                case .fileContents(let changedPaths), .fileStructure(let changedPaths):
                    if case .fileStructure = change { hasStructure = true }
                    paths.formUnion(changedPaths)
                    if paths.count > 512 {
                        paths.removeAll(keepingCapacity: false)
                        requiresRescan = true
                    }
                }
            }
            self.rootChanged = self.rootChanged || rootChanged
            guard !isScheduled else { return false }
            isScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        Task { @MainActor [weak self] in self?.deliver() }
    }

    @MainActor private func deliver() {
        let (change, rootChanged) = lock.withLock { () -> (WorkspaceChange, Bool) in
            let change: WorkspaceChange =
                requiresRescan
                ? .rescan : (hasStructure ? .fileStructure(Array(paths)) : .fileContents(Array(paths)))
            let rootChanged = self.rootChanged
            paths.removeAll(keepingCapacity: true)
            requiresRescan = false
            hasStructure = false
            self.rootChanged = false
            isScheduled = false
            return (change, rootChanged)
        }
        owner?.received(change, rootChanged: rootChanged, token: token)
    }
}

/// The opaque FSEvent reference moves once from the setup task to the main actor for cleanup. Native
/// callbacks run on a utility queue and are reduced to one bounded main-actor delivery per root.
final class StartedStream: @unchecked Sendable {
    let stream: FSEventStreamRef?
    let started: Bool
    @MainActor private(set) var isStopped = false

    init(stream: FSEventStreamRef?, started: Bool) {
        self.stream = stream
        self.started = started
    }

    @MainActor func stop() {
        guard !isStopped else { return }
        isStopped = true
        guard let stream else { return }
        if Self.requiresStop(started: started) { FSEventStreamStop(stream) }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    static func requiresStop(started: Bool) -> Bool { started }
}
