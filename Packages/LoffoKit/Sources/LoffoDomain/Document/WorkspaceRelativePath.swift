import Foundation

package enum WorkspaceRelativePath {
    package static func components(of path: String) throws -> [String] {
        // A POSIX slash separates components even when followed by a combining mark.
        let parts = path.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard !parts.isEmpty, !path.utf8.contains(0),
            parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { throw WorkspaceFailure.unavailable("The file path is outside the opened folder.") }
        return parts
    }
}
