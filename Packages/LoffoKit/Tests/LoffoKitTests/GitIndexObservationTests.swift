import Darwin
import Foundation
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

@Test @MainActor func isolatedGitComparisonDoesNotTriggerItsIndexWatcher() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let index = root.appendingPathComponent(".git/index")
    let fence = root.appendingPathComponent(".git/loffo-observation-fence")
    try Data("baseline\n".utf8).write(to: root.appendingPathComponent("file.txt"))
    try Data().write(to: fence)
    try fixture.run(["add", "file.txt"])
    try fixture.run(["commit", "-m", "baseline"])
    let revision = String(decoding: try fixture.runCapture(["rev-parse", "HEAD"]), as: UTF8.self)
        .trimmingCharacters(in: .newlines)
    let runner = GitRunner(executable: fixture.git)
    let hub = FileWatchHub()
    var events: [WorkspaceChange] = []
    let watch = await hub.observeWorkspaceChanges(root) { events.append($0) }
    defer { watch.cancel() }
    for _ in 0..<400 where !watch.isActive { try await Task.sleep(for: .milliseconds(10)) }
    try #require(watch.isActive)

    // Require actual file events as barriers. The first drains setup events and the second
    // fences the comparison without using an arbitrary duration to assert that nothing happened.
    func waitForFence(_ value: UInt8) async throws {
        let marker = try FileHandle(forWritingTo: fence)
        try marker.write(contentsOf: Data([value]))
        try marker.close()
        for _ in 0..<400 where !events.contains(where: { reports($0, path: fence) }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(events.contains(where: { reports($0, path: fence) }))
    }

    try await waitForFence(1)
    events.removeAll()
    let result = try await runner.compareWorktree(at: root, revision: revision)
    try #require(result.status == 0, Comment(rawValue: result.error))
    try await waitForFence(2)
    #expect(!events.contains(where: { reports($0, path: index) || isRescan($0) }))

    events.removeAll()
    try fixture.run(["update-index", "--chmod=+x", "file.txt"])
    for _ in 0..<400 where !events.contains(where: { reports($0, path: index) || isRescan($0) }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(events.contains(where: { reports($0, path: index) || isRescan($0) }))
}

@Test func isolatedGitIndexPreservesItsSourceTimestamp() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let index = root.appendingPathComponent(".git/index")
    try Data("baseline\n".utf8).write(to: root.appendingPathComponent("file.txt"))
    try fixture.run(["add", "file.txt"])
    let runner = GitRunner(executable: fixture.git)
    let paths = try await runner.run(GitChangeContext.paths, at: root)
    let settings = try await runner.run(GitChangeContext.config, at: root)
    let context = try GitChangeContext(paths: paths, settings: settings, revision: "")
    var source = stat()
    try #require(lstat(index.path, &source) == 0)

    try context.withEnvironment { environment in
        let directory = URL(fileURLWithPath: try #require(environment["GIT_DIR"]), isDirectory: true)
        let snapshot = directory.appendingPathComponent("index")
        var observed = stat()
        try #require(lstat(snapshot.path, &observed) == 0)
        #expect(observed.st_mtimespec.tv_sec == source.st_mtimespec.tv_sec)
        #expect(observed.st_mtimespec.tv_nsec == source.st_mtimespec.tv_nsec)
        #expect(try Data(contentsOf: snapshot) == Data(contentsOf: index))
    }
}

private func reports(_ change: WorkspaceChange, path: URL) -> Bool {
    switch change {
    case .fileContents(let urls), .fileStructure(let urls): urls.contains(path)
    case .rescan: false
    }
}

private func isRescan(_ change: WorkspaceChange) -> Bool {
    if case .rescan = change { true } else { false }
}
