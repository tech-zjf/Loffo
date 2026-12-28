import Darwin
import Foundation
import LoffoDomain

/// A window cancels its own lease. Native sources survive until their last subscriber leaves.
@MainActor public final class FileWatchHub: FileObserving {
    private struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t

        init(_ value: stat) {
            device = value.st_dev
            inode = value.st_ino
            mode = value.st_mode
        }

        var isRegularFile: Bool { mode & S_IFMT == S_IFREG }

        func hasSameVnode(as other: Self) -> Bool {
            device == other.device && inode == other.inode
        }
    }

    private enum Signature: Equatable, Sendable {
        case missing
        case present(FileIdentity, off_t, Int, Int, Int, Int)

        var identity: FileIdentity? {
            guard case .present(let identity, _, _, _, _, _) = self else { return nil }
            return identity
        }
    }

    private struct Entry {
        let id = UUID()
        var file: WatchSource?
        var descriptorIdentity: FileIdentity?
        var parent: WatchSource?
        var signature: Signature?
        var fileGeneration = UUID()
        var parentGeneration = UUID()
        var setupTask: Task<Void, Never>?
        var listeners: [UUID: Listener] = [:]
    }

    private struct Listener {
        let onChange: @MainActor @Sendable (ObservedFileChange) -> Void
        let onStatusChange: @MainActor @Sendable () -> Void
    }

    private struct PreparedWatch: Sendable {
        let source: WatchSource?
        let signature: Signature?
        let descriptorIdentity: FileIdentity?
    }

    nonisolated private static let eventQueue = DispatchQueue(
        label: "app.loffo.file-watch-events", qos: .utility)
    private var repositories: [URL: RepositoryObservation] = [:]
    private var entries: [URL: Entry] = [:]
    public init() {}

    public func observe(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void)
        -> any ObservationLease
    {
        observe(url, onChange: onChange, onStatusChange: {})
    }

    public func observe(
        _ url: URL, onChange: @escaping @MainActor @Sendable () -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        observeFileChanges(url, onChange: { _ in onChange() }, onStatusChange: onStatusChange)
    }

    public func observeFileChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (ObservedFileChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        let key = url.standardizedFileURL
        let id = UUID()
        if entries[key] == nil {
            entries[key] = Entry()
            entries[key]?.setupTask = Task { [weak self] in await self?.installInitialWatch(key) }
        }
        entries[key]?.listeners[id] = Listener(
            onChange: onChange, onStatusChange: onStatusChange)
        return Lease(
            active: { [weak self] in self?.entries[key]?.parent != nil },
            starting: { [weak self] in self?.entries[key]?.setupTask != nil },
            waitUntilReady: { [weak self] in await self?.waitForInitialWatch(key) },
            retry: { [weak self] in await self?.retryFile(key) },
            cancel: { [weak self] in self?.release(key, id: id) })
    }

    public func observeWorkspace(_ url: URL, onChange: @escaping @MainActor @Sendable () -> Void) async
        -> any ObservationLease
    {
        await observeWorkspaceChanges(url) { _ in onChange() }
    }

    public func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        await observeWorkspaceChanges(url, onChange: onChange, onStatusChange: {})
    }

    public func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) async -> any ObservationLease {
        let key = url.standardizedFileURL
        let id = UUID()
        if repositories[key] == nil { repositories[key] = RepositoryObservation(root: key) }
        guard let observation = repositories[key] else {
            return Lease(active: { false }, waitUntilReady: {}, retry: {}, cancel: {})
        }
        observation.listeners[id] = onChange
        observation.statusListeners[id] = onStatusChange
        await observation.startIfNeeded()
        return Lease(
            active: { [weak observation] in observation?.isActive == true },
            waitUntilReady: {},
            retry: { [weak self] in await self?.retryRepository(key) },
            cancel: { [weak self] in
                observation.listeners.removeValue(forKey: id)
                observation.statusListeners.removeValue(forKey: id)
                if self?.repositories[key]?.listeners.isEmpty == true {
                    self?.repositories.removeValue(forKey: key)?.stop()
                }
            })
    }

    public var repositorySubscriptionCount: Int { repositories.values.reduce(0) { $0 + $1.listeners.count } }
    public var subscriptionCount: Int { entries.values.reduce(0) { $0 + $1.listeners.count } }

    private func bindParent(_ url: URL) async {
        guard var entry = entries[url] else { return }
        let generation = UUID()
        entry.parentGeneration = generation
        entries[url] = entry
        let parentURL = url.deletingLastPathComponent()
        let prepared = await Self.prepare(parentURL) { [weak self] flags in
            await self?.parentChanged(url, flags: flags, sourceGeneration: generation)
        }
        guard var current = entries[url], current.parentGeneration == generation else {
            prepared.source?.cancel()
            return
        }
        current.parent?.cancel()
        current.parent = prepared.source
        entries[url] = current
    }

    private func installInitialWatch(_ url: URL) async {
        guard let id = entries[url]?.id else { return }
        await rebind(url)
        guard entries[url]?.id == id else { return }
        await bindParent(url)
        guard entries[url]?.id == id else { return }
        entries[url]?.setupTask = nil
        notifyStatus(url)
    }

    private func waitForInitialWatch(_ url: URL) async {
        await entries[url]?.setupTask?.value
    }

    private func parentChanged(
        _ url: URL, flags: DispatchSource.FileSystemEvent, sourceGeneration: UUID
    ) async {
        guard let entry = entries[url], entry.parentGeneration == sourceGeneration else { return }
        let previous = entry.signature
        let current = await Task.detached(priority: .utility) { Self.signature(url) }.value
        guard entries[url]?.parentGeneration == sourceGeneration else { return }
        let parentChanged = flags.contains(.delete) || flags.contains(.rename) || flags.contains(.attrib)
        if !parentChanged, let previous, let current, previous == current { return }
        if flags.contains(.delete) || flags.contains(.rename) {
            entries[url]?.parent?.cancel()
            entries[url]?.parent = nil
            await bindParent(url)
            if entries[url]?.id == entry.id, entries[url]?.parent == nil { notifyStatus(url) }
        }
        guard entries[url]?.id == entry.id else { return }
        await rebind(url)
        notify(url, change: .requiresValidation, entryID: entry.id)
    }

    private func retryFile(_ url: URL) async {
        guard entries[url] != nil else { return }
        await waitForInitialWatch(url)
        guard entries[url] != nil else { return }
        if entries[url]?.parent == nil { await bindParent(url) }
        await rebind(url)
        notifyStatus(url)
    }

    private func retryRepository(_ url: URL) async {
        guard let previous = repositories[url], !previous.isActive, !previous.isStarting else { return }
        previous.stop()
        await previous.startIfNeeded()
    }

    private func rebind(_ url: URL) async {
        guard var entry = entries[url] else { return }
        let generation = UUID()
        entry.fileGeneration = generation
        entry.file?.cancel()
        entry.file = nil
        entry.descriptorIdentity = nil
        entries[url] = entry
        let prepared = await Self.prepare(url) { [weak self] flags in
            await self?.fileChanged(url, flags: flags, sourceGeneration: generation)
        }
        guard var current = entries[url], current.fileGeneration == generation else {
            prepared.source?.cancel()
            return
        }
        current.file = prepared.source
        current.signature = prepared.signature
        current.descriptorIdentity = prepared.descriptorIdentity
        entries[url] = current
    }

    private func fileChanged(_ url: URL, flags: DispatchSource.FileSystemEvent, sourceGeneration: UUID) async
    {
        guard let entry = entries[url], entry.fileGeneration == sourceGeneration else { return }
        if flags.contains(.delete) || flags.contains(.rename) {
            await rebind(url)
            notify(url, change: .requiresValidation, entryID: entry.id)
            return
        }
        let signature = await Task.detached(priority: .utility) { Self.signature(url) }.value
        guard entries[url]?.fileGeneration == sourceGeneration else { return }
        entries[url]?.signature = signature
        let writeFlags: DispatchSource.FileSystemEvent = [.write, .extend]
        let change: ObservedFileChange
        if !flags.isEmpty, flags.subtracting(writeFlags).isEmpty,
            let identity = signature?.identity, identity.isRegularFile, identity == entry.signature?.identity,
            let descriptorIdentity = entry.descriptorIdentity, identity.hasSameVnode(as: descriptorIdentity)
        {
            change = .contents
        } else {
            change = .requiresValidation
        }
        notify(url, change: change, entryID: entry.id)
    }

    private static func prepare(
        _ url: URL,
        event: @escaping @MainActor @Sendable (DispatchSource.FileSystemEvent) async -> Void
    ) async -> PreparedWatch {
        await Task.detached(priority: .utility) {
            let signature = Self.signature(url)
            guard !Self.isDirectorySymlink(url) else {
                return PreparedWatch(source: nil, signature: signature, descriptorIdentity: nil)
            }
            let descriptor = open(url.path, O_EVTONLY)
            guard descriptor >= 0 else {
                return PreparedWatch(source: nil, signature: signature, descriptorIdentity: nil)
            }
            var descriptorStat = stat()
            let identity = fstat(descriptor, &descriptorStat) == 0 ? FileIdentity(descriptorStat) : nil
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor,
                eventMask: [.write, .delete, .rename, .attrib, .extend],
                queue: Self.eventQueue)
            let relay = WatchEventRelay(event: event)
            source.setEventHandler { [weak source, relay] in
                guard let flags = source?.data, !flags.isEmpty else { return }
                relay.submit(flags)
            }
            source.setCancelHandler { close(descriptor) }
            source.resume()
            return PreparedWatch(
                source: WatchSource(source), signature: signature, descriptorIdentity: identity)
        }.value
    }

    private nonisolated static func isDirectorySymlink(_ url: URL) -> Bool {
        var link = stat()
        var target = stat()
        return lstat(url.path, &link) == 0 && link.st_mode & S_IFMT == S_IFLNK
            && stat(url.path, &target) == 0 && target.st_mode & S_IFMT == S_IFDIR
    }

    private nonisolated static func signature(_ url: URL) -> Signature? {
        var value = stat()
        guard lstat(url.path, &value) == 0 else {
            return errno == ENOENT || errno == ENOTDIR ? .missing : nil
        }
        return .present(
            FileIdentity(value), value.st_size,
            value.st_mtimespec.tv_sec, value.st_mtimespec.tv_nsec,
            value.st_ctimespec.tv_sec, value.st_ctimespec.tv_nsec)
    }

    private func notify(_ url: URL, change: ObservedFileChange, entryID: UUID) {
        guard let entry = entries[url], entry.id == entryID else { return }
        for listener in Array(entry.listeners.values) { listener.onChange(change) }
    }

    private func notifyStatus(_ url: URL) {
        guard let listeners = entries[url]?.listeners else { return }
        for listener in Array(listeners.values) { listener.onStatusChange() }
    }

    private func release(_ url: URL, id: UUID) {
        entries[url]?.listeners.removeValue(forKey: id)
        if entries[url]?.listeners.isEmpty == true {
            let entry = entries.removeValue(forKey: url)
            entry?.file?.cancel()
            entry?.parent?.cancel()
        }
    }
}

/// Coalesces a source's event bitmask before returning to the main actor.
private final class WatchEventRelay: @unchecked Sendable {
    private let lock = NSLock()
    private let event: @MainActor @Sendable (DispatchSource.FileSystemEvent) async -> Void
    private var pending: DispatchSource.FileSystemEvent = []
    private var isScheduled = false

    init(event: @escaping @MainActor @Sendable (DispatchSource.FileSystemEvent) async -> Void) {
        self.event = event
    }

    func submit(_ flags: DispatchSource.FileSystemEvent) {
        lock.lock()
        pending.formUnion(flags)
        let shouldSchedule = !isScheduled
        isScheduled = true
        lock.unlock()
        guard shouldSchedule else { return }
        Task { @MainActor [weak self] in await self?.deliver() }
    }

    @MainActor private func deliver() async {
        while true {
            let flags = lock.withLock {
                let flags = pending
                pending = []
                if flags.isEmpty { isScheduled = false }
                return flags
            }
            guard !flags.isEmpty else { return }
            await event(flags)
        }
    }
}

private final class WatchSource: @unchecked Sendable {
    private let source: any DispatchSourceFileSystemObject
    init(_ source: any DispatchSourceFileSystemObject) { self.source = source }
    func cancel() { source.cancel() }
}

@MainActor private final class Lease: ObservationLease {
    private var action: (() -> Void)?
    private let active: () -> Bool
    private let starting: () -> Bool
    private var readinessAction: (() async -> Void)?
    private let retryAction: () async -> Void
    init(
        active: @escaping () -> Bool,
        starting: @escaping () -> Bool = { false },
        waitUntilReady: @escaping () async -> Void,
        retry: @escaping () async -> Void,
        cancel: @escaping () -> Void
    ) {
        self.active = active
        self.starting = starting
        readinessAction = waitUntilReady
        retryAction = retry
        action = cancel
    }
    var isActive: Bool { action != nil && active() }
    var isStarting: Bool { action != nil && starting() }
    func waitUntilReady() async { if action != nil { await readinessAction?() } }
    func retry() async { if action != nil && !isActive { await retryAction() } }
    func cancel() {
        action?()
        action = nil
        readinessAction = nil
    }
}
