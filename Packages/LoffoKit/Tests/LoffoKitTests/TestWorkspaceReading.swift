import Foundation
import LoffoDomain

/// Synthetic workspaces opt into deterministic Git behavior only inside tests.
/// Production providers must implement branch lookup and comparison validation themselves.
protocol TestWorkspaceReading: WorkspaceReading {}

extension TestWorkspaceReading {
    /// Synthetic repositories use their fixture tree as their explicitly declared change set.
    func changes(in root: URL) async throws -> FileListing { try await files(in: root) }

    func branch(in root: URL) async throws -> String { "test" }

    func validateComparison(in root: URL, path: String) async throws {}
}
