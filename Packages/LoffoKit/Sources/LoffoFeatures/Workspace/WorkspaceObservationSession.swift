import Foundation
import LoffoDomain

/// Owns the observer leases attached to one visible workspace window.
@MainActor final class WorkspaceObservationSession {
    private let observer: any FileObserving
    private var workspaceLeases: [any ObservationLease] = []
    private var repositoryFileLeases: [URL: any ObservationLease] = [:]
    private var repositoryFileGenerations: [URL: UUID] = [:]
    private var companion: (id: UUID, lease: any ObservationLease)?
    private var selectedFileLease: (any ObservationLease)?
    private var rootTemporarilyUnavailable = false
    private var generation = UUID()
    private var selectedFileGeneration = UUID()

    /// True while repository-wide FSEvents and Git metadata watches remain active.
    /// Switching the selected file must not invalidate other files' review marks while this holds.
    var isRepositoryMonitoringAvailable: Bool {
        !rootTemporarilyUnavailable && !workspaceLeases.isEmpty
            && workspaceLeases.allSatisfy(\.isActive)
            && repositoryFileLeases.values.allSatisfy(\.isActive)
    }

    var isSelectedFileStarting: Bool {
        selectedFileLease?.isStarting == true
    }

    var isSelectedFileMonitoringFailed: Bool {
        guard let lease = selectedFileLease else { return false }
        return !lease.isActive && !lease.isStarting
    }

    var isMonitoringAvailable: Bool {
        isRepositoryMonitoringAvailable
            && (selectedFileLease?.isActive ?? true) && (companion?.lease.isActive ?? true)
    }

    init(observer: any FileObserving) {
        self.observer = observer
    }

    func observeWorkspace(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void = {}
    ) async {
        let expectedGeneration = generation
        let lease = await observer.observeWorkspaceChanges(
            url,
            onChange: { [weak self] change in
                guard self?.generation == expectedGeneration else { return }
                onChange(change)
            },
            onStatusChange: { [weak self] in
                guard self?.generation == expectedGeneration else { return }
                onStatusChange()
            })
        guard generation == expectedGeneration else {
            lease.cancel()
            return
        }
        workspaceLeases.append(lease)
    }

    func bindRepositoryFiles(
        _ files: [URL], onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) {
        let expectedGeneration = generation
        let desired = Set(files)
        for path in repositoryFileLeases.keys.filter({ !desired.contains($0) }) {
            repositoryFileLeases.removeValue(forKey: path)?.cancel()
            repositoryFileGenerations.removeValue(forKey: path)
        }
        for path in desired where repositoryFileLeases[path] == nil {
            let subscription = UUID()
            repositoryFileGenerations[path] = subscription
            repositoryFileLeases[path] = observer.observe(
                path,
                onChange: { [weak self] in
                    guard let self, self.generation == expectedGeneration,
                        self.repositoryFileGenerations[path] == subscription
                    else { return }
                    onChange(.rescan)
                },
                onStatusChange: { [weak self] in
                    guard let self, self.generation == expectedGeneration,
                        self.repositoryFileGenerations[path] == subscription
                    else { return }
                    onStatusChange()
                })
        }
    }

    func waitForRepositoryFiles(_ files: [URL]) async {
        for path in files.sorted(by: { $0.path < $1.path }) {
            await repositoryFileLeases[path]?.waitUntilReady()
        }
    }

    func observeSelectedFile(
        _ url: URL, onChange: @escaping @MainActor @Sendable (ObservedFileChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) {
        selectedFileLease?.cancel()
        selectedFileGeneration = UUID()
        let generation = selectedFileGeneration
        selectedFileLease = observer.observeFileChanges(
            url,
            onChange: { [weak self] change in
                guard self?.selectedFileGeneration == generation else { return }
                onChange(change)
            },
            onStatusChange: { [weak self] in
                guard self?.selectedFileGeneration == generation else { return }
                onStatusChange()
            })
    }

    func noteRootTemporarilyUnavailable() {
        rootTemporarilyUnavailable = true
    }

    func confirmRootAvailable() {
        rootTemporarilyUnavailable = false
    }

    func trackCompanion(_ lease: any ObservationLease, id: UUID) {
        companion?.lease.cancel()
        companion = (id, lease)
    }

    func clearCompanion(_ id: UUID) {
        if companion?.id == id { companion = nil }
    }

    func retryAll() async {
        await companion?.lease.retry()
        for lease in workspaceLeases { await lease.retry() }
        for lease in repositoryFileLeases.values { await lease.retry() }
        await selectedFileLease?.retry()
    }

    func clearSelectedFile() {
        selectedFileGeneration = UUID()
        selectedFileLease?.cancel()
        selectedFileLease = nil
    }

    func cancelAll() {
        generation = UUID()
        companion?.lease.cancel()
        companion = nil
        clearSelectedFile()
        for lease in workspaceLeases { lease.cancel() }
        workspaceLeases = []
        for lease in repositoryFileLeases.values { lease.cancel() }
        repositoryFileLeases = [:]
        repositoryFileGenerations = [:]
        rootTemporarilyUnavailable = false
    }
}
