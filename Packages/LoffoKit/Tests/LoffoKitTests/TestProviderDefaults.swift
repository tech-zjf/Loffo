import Foundation
import LoffoDomain

/// Minimal syntax behavior is available only to deterministic test doubles.
protocol TestSyntaxProviding: SyntaxProviding {}

protocol TestDiffComputing: DiffComputing {
    func compare(before: String, after: String) async throws -> DiffResult
}

extension TestDiffComputing {
    func compare(before: String, after: String, options: DiffOptions) async throws -> DiffResult {
        let result = try await compare(before: before, after: after)
        return DiffResult(lines: result.lines, isCoarse: result.isCoarse, options: options)
    }
}

extension TestSyntaxProviding {
    func highlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights {
        SyntaxHighlights(spans: await highlights(for: snapshot), isLimited: false)
    }

    func transientHighlightsWithStatus(for snapshot: TextSnapshot) async -> SyntaxHighlights {
        await highlightsWithStatus(for: snapshot)
    }
}

@MainActor protocol TestObservationLease: ObservationLease {}

extension TestObservationLease {
    func waitUntilReady() async {}
    func retry() async {}
}

@MainActor protocol TestFileObserving: FileObserving {}

extension TestFileObserving {
    func observe(
        _ url: URL, onChange: @escaping @MainActor @Sendable () -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        observe(url, onChange: onChange)
    }

    func observeFileChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (ObservedFileChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) -> any ObservationLease {
        observe(url, onChange: { onChange(.requiresValidation) }, onStatusChange: onStatusChange)
    }

    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void
    ) async -> any ObservationLease {
        await observeWorkspace(url) { onChange(.rescan) }
    }

    func observeWorkspaceChanges(
        _ url: URL, onChange: @escaping @MainActor @Sendable (WorkspaceChange) -> Void,
        onStatusChange: @escaping @MainActor @Sendable () -> Void
    ) async -> any ObservationLease {
        // Most unit observers model content events only; readiness tests override this explicitly.
        await observeWorkspaceChanges(url, onChange: onChange)
    }

    func observeWorkspace(
        _ url: URL, onChange: @escaping @MainActor @Sendable () -> Void
    ) async -> any ObservationLease {
        observe(url, onChange: onChange)
    }
}
