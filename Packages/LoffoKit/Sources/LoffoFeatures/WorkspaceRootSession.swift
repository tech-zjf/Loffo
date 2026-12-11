import Combine
import Foundation
import LoffoDomain

/// Owns a window's requested/open root identity and invalidation epoch.
@MainActor final class WorkspaceRootSession {
    enum State {
        case closed
        case requested(URL)
        case opened(OpenedWorkspaceRoot)
    }

    private(set) var state: State = .closed
    private(set) var epoch = UUID()
    private(set) var missingRootRetries = 0
    let didUpdate = PassthroughSubject<Void, Never>()

    var root: URL? {
        guard case .opened(let opened) = state else { return nil }
        return opened.url
    }

    var displayedRoot: URL? {
        if case .requested(let url) = state { return url }
        return root
    }

    var rootIdentity: WorkspaceRootIdentity? {
        guard case .opened(let opened) = state else { return nil }
        return opened.identity
    }

    func request(_ url: URL) {
        state = .requested(url)
        didUpdate.send()
    }

    @discardableResult
    func publishOpened(_ opened: OpenedWorkspaceRoot, for expectedEpoch: UUID) -> Bool {
        guard epoch == expectedEpoch else { return false }
        state = .opened(opened)
        missingRootRetries = 0
        didUpdate.send()
        return true
    }

    @discardableResult
    func close() -> UUID {
        epoch = UUID()
        state = .closed
        missingRootRetries = 0
        didUpdate.send()
        return epoch
    }

    func confirmRootAvailable() {
        missingRootRetries = 0
    }

    /// Returns true after three consecutive temporary-missing checks.
    func recordMissingRootRetry() -> Bool {
        missingRootRetries += 1
        return missingRootRetries >= 3
    }
}
