import Foundation
import LoffoDomain
import LoffoInfrastructure
import Testing

private enum ObservedFileMutation: String, CaseIterable, Sendable {
    case inPlaceWrite
    case replacement
    case modeChange

    func apply(to file: URL) throws {
        switch self {
        case .inPlaceWrite:
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data("next".utf8))
            try handle.close()
        case .replacement:
            try Data("next".utf8).write(to: file, options: .atomic)
        case .modeChange:
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
    }
}

@Test(arguments: ObservedFileMutation.allCases)
@MainActor private func fileWatchHubDistinguishesInPlaceWritesFromHardChanges(
    mutation: ObservedFileMutation
) async throws {
    let directory = try TemporaryFolder()
    let file = directory.url.appendingPathComponent("sample.txt")
    try Data("base".utf8).write(to: file)
    let hub = FileWatchHub()
    let observation = ObservedFileChangeRecorder()
    let lease = hub.observeFileChanges(
        file, onChange: { observation.changes.append($0) }, onStatusChange: {})
    defer { lease.cancel() }
    await lease.waitUntilReady()
    #expect(lease.isActive)
    #expect(observation.changes.isEmpty)
    try mutation.apply(to: file)
    for _ in 0..<300 where observation.changes.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    let change = try #require(observation.changes.first)
    switch (mutation, change) {
    case (.inPlaceWrite, .contents), (.replacement, .requiresValidation), (.modeChange, .requiresValidation):
        break
    default:
        Issue.record("Unexpected native watcher event for \(mutation)")
    }
}

@MainActor private final class ObservedFileChangeRecorder {
    var changes: [ObservedFileChange] = []
}
