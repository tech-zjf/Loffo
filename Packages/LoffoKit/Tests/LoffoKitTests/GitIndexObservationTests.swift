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
    let watcherBecameActive = watch.isActive
    try #require(watcherBecameActive, "Workspace watcher did not become active")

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

@Test @MainActor func splitIndexCreationIsObservedAsRepositoryChange() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let gitDirectory = root.appendingPathComponent(".git", isDirectory: true)
    let fence = gitDirectory.appendingPathComponent("loffo-split-index-fence")
    try Data("baseline\n".utf8).write(to: root.appendingPathComponent("file.txt"))
    try Data().write(to: fence)
    try fixture.run(["add", "file.txt"])
    try fixture.run(["commit", "-m", "baseline"])

    let hub = FileWatchHub()
    var events: [WorkspaceChange] = []
    let watch = await hub.observeWorkspaceChanges(root) { events.append($0) }
    defer { watch.cancel() }
    for _ in 0..<400 where !watch.isActive { try await Task.sleep(for: .milliseconds(10)) }
    try #require(watch.isActive, "Workspace watcher did not become active")

    // Fence initial FSEvents replay so the assertion observes the Git operation below.
    try Data([1]).write(to: fence)
    for _ in 0..<400 where !events.contains(where: { reports($0, path: fence) }) {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(events.contains(where: { reports($0, path: fence) }))
    events.removeAll()

    try fixture.run(["update-index", "--split-index"])
    let sharedIndexes = try FileManager.default.contentsOfDirectory(
        at: gitDirectory, includingPropertiesForKeys: nil
    ).filter { $0.lastPathComponent.hasPrefix("sharedindex.") }
    let sharedIndex = try #require(sharedIndexes.first, "Git did not create its shared index")
    func reportsSharedIndex(_ change: WorkspaceChange) -> Bool {
        switch change {
        case .fileContents(let urls), .fileStructure(let urls):
            urls.contains { $0.lastPathComponent == sharedIndex.lastPathComponent }
        case .rescan:
            true
        }
    }
    for _ in 0..<400 where !events.contains(where: reportsSharedIndex) {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(events.contains(where: reportsSharedIndex))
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
    let context = try GitChangeContext(paths: paths, settings: settings, capturedCommit: nil)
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

@Test(arguments: ["sha1", "sha256"])
func isolatedGitStatusUsesTheCapturedHeadAndIndex(objectFormat: String) async throws {
    let fixture = try GitFixture(objectFormat: objectFormat)
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let runner = GitRunner(executable: fixture.git)
    let paths = try await runner.run(GitChangeContext.paths, at: root)
    let settings = try await runner.run(GitChangeContext.config, at: root)
    let file = root.appendingPathComponent("review.txt")
    let index = root.appendingPathComponent(".git/index")
    let status = ["--no-optional-locks", "status", "--porcelain=v2", "-z"]
    try Data("first version\n".utf8).write(to: file)
    try fixture.run(["add", "review.txt"])
    let initial = try GitChangeContext(paths: paths, settings: settings, capturedCommit: nil)
    let stagedAddition = try fixture.runCapture(status)
    #expect(stagedAddition.starts(with: "1 A. ".utf8))
    let isolatedAddition = try initial.withEnvironment { try fixture.runCapture(status, environment: $0) }
    #expect(isolatedAddition == stagedAddition)

    try fixture.run(["commit", "-m", "base"])
    let head = String(decoding: try fixture.runCapture(["rev-parse", "HEAD"]), as: UTF8.self)
        .trimmingCharacters(in: .newlines)
    try Data("staged version\n".utf8).write(to: file)
    try fixture.run(["add", "review.txt"])
    try Data("working version\n".utf8).write(to: file)
    let partial = try fixture.runCapture(status)
    #expect(partial.starts(with: "1 MM ".utf8))
    let context = try GitChangeContext(paths: paths, settings: settings, capturedCommit: head)
    let originalIndex = try Data(contentsOf: index)
    try context.withEnvironment { environment in
        #expect(try fixture.runCapture(status, environment: environment) == partial)
        #expect(try Data(contentsOf: index) == originalIndex)
        // An external client can advance both HEAD and the real index while the captured pair is in use.
        try fixture.run(["commit", "-am", "external update"])
        #expect(try fixture.runCapture(status).isEmpty)
        #expect(
            try fixture.runCapture(["rev-parse", "HEAD"], environment: environment)
                == Data((head + "\n").utf8))
        #expect(try fixture.runCapture(status, environment: environment) == partial)
    }
}

@Test func isolatedGitStatusRetainsRenamePathsAndUnmergedStages() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let conflicted = root.appendingPathComponent("conflict.txt")
    let oldPath = "old\tname.txt"
    let newPath = "new\nname.txt"
    try Data("base\n".utf8).write(to: conflicted)
    try Data("rename source\n".utf8).write(to: root.appendingPathComponent(oldPath))
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "base"])
    try fixture.run(["switch", "-c", "left"])
    try Data("left\n".utf8).write(to: conflicted)
    try fixture.run(["commit", "-am", "left"])
    try fixture.run(["switch", "-c", "right", "HEAD~1"])
    try Data("right\n".utf8).write(to: conflicted)
    try fixture.run(["commit", "-am", "right"])
    #expect(fixture.runAllowingFailure(["merge", "left"]) == 1)
    try fixture.run(["mv", "--", oldPath, newPath])

    let head = String(decoding: try fixture.runCapture(["rev-parse", "HEAD"]), as: UTF8.self)
        .trimmingCharacters(in: .newlines)
    let runner = GitRunner(executable: fixture.git)
    let paths = try await runner.run(GitChangeContext.paths, at: root)
    let settings = try await runner.run(GitChangeContext.config, at: root)
    let context = try GitChangeContext(paths: paths, settings: settings, capturedCommit: head)
    let status = ["--no-optional-locks", "status", "--renames", "--porcelain=v2", "-z"]
    let stages = ["ls-files", "--unmerged", "-z"]
    let expectedStatus = try fixture.runCapture(status)
    let records = GitPathListing.nulSeparatedRecords(in: expectedStatus)
    #expect(records.contains { $0.starts(with: "u UU ".utf8) })
    let rename = try #require(records.firstIndex { $0.starts(with: "2 R. ".utf8) })
    #expect(records[rename].suffix(newPath.utf8.count).elementsEqual(newPath.utf8))
    #expect(records.dropFirst(rename + 1).first == Data(oldPath.utf8))
    let expectedStages = try fixture.runCapture(stages)
    #expect(GitPathListing.nulSeparatedRecords(in: expectedStages).count == 3)
    let index = root.appendingPathComponent(".git/index")
    let originalIndex = try Data(contentsOf: index)
    func blob(_ spec: String) throws -> StagingRecord.Object {
        let value = try fixture.runCapture(["rev-parse", spec])
        return .init(
            mode: 0o100644, id: String(decoding: value, as: UTF8.self).trimmingCharacters(in: .newlines))
    }
    let typed = try await runner.stagingListing(at: root, capturedCommit: head).records
    let ancestor = try blob(":1:conflict.txt")
    let ours = try blob(":2:conflict.txt")
    let theirs = try blob(":3:conflict.txt")
    let moved = try blob("HEAD:" + oldPath)
    #expect(typed.count == 2)
    #expect(
        typed.contains(
            .conflict(
                path: Data("conflict.txt".utf8), kind: "UU", ancestor: ancestor,
                ours: ours, theirs: theirs, worktreeMode: 0o100644, submodule: "N...")))
    #expect(
        typed.contains(
            .tracked(
                path: Data(newPath.utf8), originalPath: Data(oldPath.utf8),
                staged: .renamed, unstaged: .unchanged, head: moved, index: moved, worktreeMode: 0o100644,
                submodule: "N...")))
    try context.withEnvironment { environment in
        let observedStatus = try fixture.runCapture(status, environment: environment)
        let observedStages = try fixture.runCapture(stages, environment: environment)
        #expect(observedStatus == expectedStatus)
        #expect(observedStages == expectedStages)
    }
    #expect(try Data(contentsOf: index) == originalIndex)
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
