import Foundation
import LoffoDomain

/// Synthetic workspaces opt into deterministic Git behavior only inside tests.
/// Production providers must implement branch lookup and comparison validation themselves.
protocol TestWorkspaceReading: WorkspaceReading {}

extension TestWorkspaceReading {
    func branch(in root: URL) async throws -> String { "test" }

    func validateComparison(in root: URL, path: String) async throws {}
}
