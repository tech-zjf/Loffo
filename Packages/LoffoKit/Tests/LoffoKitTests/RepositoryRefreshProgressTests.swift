import Combine
import Foundation
import LoffoDiff
import LoffoDomain
import LoffoProcessing
import LoffoSyntax
import Testing

@testable import LoffoFeatures
@testable import LoffoInfrastructure

@Test @MainActor func sustainedRepositoryEventsPublishBeforeWritesStop() async throws {
    let fixture = try TemporaryFolder()
    let home = fixture.url.resolvingSymlinksInPath()
    let root = home.appendingPathComponent("worktree", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let gitCandidates = [
        ProcessInfo.processInfo.environment["LOFFO_GIT_EXECUTABLE"],
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/Library/Developer/CommandLineTools/usr/bin/git", "/opt/homebrew/bin/git",
    ].compactMap { $0 }
    let gitPath = try #require(gitCandidates.first { FileManager.default.isExecutableFile(atPath: $0) })
    let git = URL(fileURLWithPath: gitPath)
    let environment = ["HOME": home.path, "XDG_CONFIG_HOME": home.appendingPathComponent("config").path]
    let runner = GitRunner(executable: git, environment: environment)
    try "baseline\n".write(to: root.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
    for arguments in [
        ["init", "--template="], ["add", "base.txt"],
        ["-c", "user.name=Loffo Test", "-c", "user.email=test@example.invalid", "commit", "-m", "base"],
    ] {
        let result = try await runner.run(arguments, at: root)
        try #require(result.status == 0, Comment(rawValue: result.error))
    }

    let workspace = LocalWorkspace(gitExecutable: git, environment: environment)
    let hub = FileWatchHub()
    let budget = WorkAdmission()
    let navigation = NavigationIndexStore(admission: budget)
    let syntax = TreeSyntax(admission: budget)
    let diff = LineDiff(admission: budget)
    let closing = WorkspaceModel(
        workspace: workspace, syntax: syntax, diff: diff, observer: hub,
        processingAdmission: budget, navigationIndices: navigation)
    let survivor = WorkspaceModel(
        workspace: workspace, syntax: syntax, diff: diff, observer: hub,
        processingAdmission: budget, navigationIndices: navigation)
    defer {
        closing.close()
        survivor.close()
    }
    let clock = ContinuousClock()
    var rescans: [ContinuousClock.Instant] = []
    let probe = await hub.observeWorkspaceChanges(root) { change in
        switch change {
        case .rescan, .fileStructure: rescans.append(clock.now)
        case .fileContents: break
        }
    }
    defer { probe.cancel() }
    await closing.open(root)
    await survivor.open(root)
    for _ in 0..<400
    where closing.changesIndicator != .clean || survivor.changesIndicator != .clean || !probe.isActive {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(closing.changesIndicator == .clean && survivor.changesIndicator == .clean && probe.isActive)
    try #require(survivor.files.map(\.path) == ["base.txt"])

    var changesProgress: [ContinuousClock.Instant] = []
    var filesProgress: [ContinuousClock.Instant] = []
    let changesPublication = survivor.$changedFiles.sink { files in
        if !files.isEmpty { changesProgress.append(clock.now) }
    }
    let filesPublication = survivor.$files.sink { files in
        if files.count > 1 { filesProgress.append(clock.now) }
    }
    defer {
        changesPublication.cancel()
        filesPublication.cancel()
    }

    let count = 180
    let liveCount = 8
    let names = (0..<count).map { "burst-\($0).txt" }
    let startedAt = clock.now
    let writer = Task.detached { [fixture] in
        defer { withExtendedLifetime(fixture) {} }
        for index in names.indices {
            try Task.checkCancellation()
            let file = root.appendingPathComponent(names[index])
            try "\(index)\n".write(to: file, atomically: true, encoding: .utf8)
            if index >= liveCount {
                try FileManager.default.removeItem(at: root.appendingPathComponent(names[index - liveCount]))
            }
            if index < names.count - 1 { try await Task.sleep(for: .milliseconds(30)) }
        }
        return clock.now
    }
    defer { writer.cancel() }

    // Wait until the real stream has delivered multiple mutation batches before closing a subscriber.
    for _ in 0..<150 where rescans.filter({ $0 >= startedAt }).count < 2 {
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(rescans.filter { $0 >= startedAt }.count >= 2)
    let leasesBeforeClose = hub.repositorySubscriptionCount
    closing.close()
    let closedAt = clock.now
    #expect(hub.repositorySubscriptionCount < leasesBeforeClose)
    #expect(closing.root == nil)

    let endedAt = try await writer.value
    let observed = rescans.filter { $0 >= closedAt && $0 < endedAt }
    try #require(observed.count >= 3, "Expected multiple real structural events while the survivor was open")
    let interimChanges = changesProgress.filter { $0 >= observed[0] && $0 < endedAt }
    let interimFiles = filesProgress.filter { $0 >= observed[0] && $0 < endedAt }
    #expect(
        !interimChanges.isEmpty,
        "No Changes publication until after writes stopped across \(observed.count) events")
    #expect(
        !interimFiles.isEmpty, "No Files publication while writes continued across \(observed.count) events")
    print(
        "G3 sustained writes: \(observed.count) FSEvents batches, "
            + "\(interimFiles.count) Files publications, \(interimChanges.count) Changes publications before stop"
    )

    let expectedChanges = Set(names.suffix(liveCount))
    let expectedFiles = expectedChanges.union(["base.txt"])
    for _ in 0..<500
    where survivor.changesIndicator != .count(liveCount)
        || Set(survivor.changedFiles.map(\.path)) != expectedChanges
        || Set(survivor.files.map(\.path)) != expectedFiles
    {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(survivor.changesIndicator == .count(liveCount))
    #expect(Set(survivor.changedFiles.map(\.path)) == expectedChanges)
    #expect(Set(survivor.files.map(\.path)) == expectedFiles)
    #expect(closing.files.isEmpty && closing.changedFiles.isEmpty)
    probe.cancel()
    #expect(hub.repositorySubscriptionCount > 0)
    survivor.close()
    #expect(hub.repositorySubscriptionCount == 0 && hub.subscriptionCount == 0)
}
