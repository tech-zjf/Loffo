import Darwin
import Foundation
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

@Test func pinnedGitDirectoryAliasSurvivesPathReplacement() throws {
    let folder = try TemporaryFolder()
    let selected = folder.url.appendingPathComponent("selected", isDirectory: true)
    let replacement = folder.url.appendingPathComponent("replacement", isDirectory: true)
    let moved = folder.url.appendingPathComponent("moved", isDirectory: true)
    try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)

    let selectedIdentity = try directoryIdentity(at: selected)
    let pin = try PinnedGitDirectory(at: selected, expectedIdentity: selectedIdentity)
    try FileManager.default.moveItem(at: selected, to: moved)
    try FileManager.default.moveItem(at: replacement, to: selected)

    #expect(try directoryIdentity(at: pin.aliasURL) == selectedIdentity)
    #expect(try directoryIdentity(at: selected) != selectedIdentity)
    do {
        _ = try PinnedGitDirectory(at: selected, expectedIdentity: selectedIdentity)
        Issue.record("A replacement directory must not satisfy the captured identity")
    } catch let failure as WorkspaceFailure {
        if case .workspaceRootChanged = failure {
            #expect(true)
        } else {
            Issue.record("Expected the captured directory identity to be rejected")
        }
    }
}

@Test func pinnedGitRepositoryUsesOriginalWorktreeAndIndexAfterReplacement() throws {
    let original = try GitFixture()
    let replacement = try GitFixture()
    let root = original.folder.url
    let moved = root.deletingLastPathComponent().appendingPathComponent("moved-\(UUID())", isDirectory: true)
    try Data("original\n".utf8).write(to: root.appendingPathComponent("target.txt"))
    try original.run(["add", "target.txt"])
    try original.run(["commit", "-m", "original"])
    let originalRevision = try original.runCapture(["rev-parse", "HEAD"])
    let originalBlob = try original.runCapture(["rev-parse", "HEAD:target.txt"])

    try Data("replacement\n".utf8).write(to: replacement.folder.url.appendingPathComponent("target.txt"))
    try replacement.run(["add", "target.txt"])
    try replacement.run(["commit", "-m", "replacement"])
    let replacementRevision = try replacement.runCapture(["rev-parse", "HEAD"])
    let gitDirectory = root.appendingPathComponent(".git", isDirectory: true)
    let gitPin = try PinnedGitDirectory(
        at: gitDirectory, expectedIdentity: directoryIdentity(at: gitDirectory))

    try FileManager.default.moveItem(at: root, to: moved)
    try FileManager.default.moveItem(at: replacement.folder.url, to: root)
    defer { try? FileManager.default.removeItem(at: moved) }

    let pinnedRevision = try gitOutput(
        original.git, currentDirectory: gitPin.aliasURL,
        environment: [
            "GIT_DIR": ".",
            "GIT_WORK_TREE": "..",
        ], arguments: ["rev-parse", "HEAD"])
    let pinnedIndex = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: ["GIT_INDEX_FILE": gitPin.aliasURL.appendingPathComponent("index").path],
        arguments: ["ls-files", "--stage"])
    let originalObject = String(decoding: originalBlob, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try gitOutput(
        original.git, currentDirectory: gitPin.aliasURL,
        environment: [
            "GIT_DIR": ".",
            "GIT_WORK_TREE": "..",
            "GIT_INDEX_FILE": gitPin.aliasURL.appendingPathComponent("index").path,
        ], arguments: ["update-index", "--add", "--cacheinfo", "100644,\(originalObject),pinned-copy.txt"])
    let pinnedIndexAfterWrite = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: ["GIT_INDEX_FILE": gitPin.aliasURL.appendingPathComponent("index").path],
        arguments: ["ls-files", "--stage"])
    let replacementIndexAfterWrite = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: [:], arguments: ["ls-files", "--stage"])
    let replacementAtOriginalPath = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: [:], arguments: ["rev-parse", "HEAD"])

    #expect(
        pinnedRevision.trimmingCharacters(in: .whitespacesAndNewlines)
            == String(decoding: originalRevision, as: UTF8.self).trimmingCharacters(
                in: .whitespacesAndNewlines))
    #expect(
        replacementAtOriginalPath.trimmingCharacters(in: .whitespacesAndNewlines)
            == String(decoding: replacementRevision, as: UTF8.self).trimmingCharacters(
                in: .whitespacesAndNewlines))
    #expect(pinnedRevision != replacementAtOriginalPath)
    #expect(
        pinnedIndex.contains(originalObject),
        Comment(
            rawValue: "The explicit Git index must stay bound to the pinned git directory: \(pinnedIndex)"))
    #expect(pinnedIndexAfterWrite.contains("pinned-copy.txt"))
    #expect(!replacementIndexAfterWrite.contains("pinned-copy.txt"))
    #expect(replacementIndexAfterWrite.contains("target.txt"))
}

@Test func pinnedLinkedWorktreeKeepsItsIndexBoundToItsOriginalCommonDirectory() async throws {
    let original = try GitFixture()
    let replacement = try GitFixture()
    let root = original.folder.url
    let linked = root.deletingLastPathComponent().appendingPathComponent(
        "linked-\(UUID())", isDirectory: true)
    try Data("original linked base\n".utf8).write(to: root.appendingPathComponent("target.txt"))
    try original.run(["add", "target.txt"])
    try original.run(["commit", "-m", "original"])
    let originalRevision = try original.runCapture(["rev-parse", "HEAD"])
    let originalBlob = try original.runCapture(["rev-parse", "HEAD:target.txt"])
    try original.run(["worktree", "add", "-b", "feature", linked.path])
    defer { try? FileManager.default.removeItem(at: linked) }

    try Data("replacement\n".utf8).write(to: replacement.folder.url.appendingPathComponent("other.txt"))
    try replacement.run(["add", "other.txt"])
    try replacement.run(["commit", "-m", "replacement"])

    let gitDirectoryPath = URL(
        fileURLWithPath: try gitOutput(
            original.git, currentDirectory: linked, environment: [:],
            arguments: ["rev-parse", "--path-format=absolute", "--absolute-git-dir"]
        )
        .trimmingCharacters(in: .whitespacesAndNewlines),
        isDirectory: true)
    let commonDirectoryPath = root.appendingPathComponent(".git", isDirectory: true)
    let gitPin = try PinnedGitDirectory(
        at: gitDirectoryPath, expectedIdentity: directoryIdentity(at: gitDirectoryPath))
    let commonPin = try PinnedGitDirectory(
        at: commonDirectoryPath, expectedIdentity: directoryIdentity(at: commonDirectoryPath))
    let linkedPin = try PinnedGitDirectory(at: linked, expectedIdentity: directoryIdentity(at: linked))

    let movedCommon = root.appendingPathComponent("moved-common", isDirectory: true)
    try FileManager.default.moveItem(at: commonDirectoryPath, to: movedCommon)
    try FileManager.default.moveItem(
        at: replacement.folder.url.appendingPathComponent(".git", isDirectory: true),
        to: commonDirectoryPath)

    let pinnedRevision = try gitOutput(
        original.git, currentDirectory: gitPin.aliasURL,
        environment: ["GIT_DIR": ".", "GIT_WORK_TREE": linked.path],
        arguments: ["rev-parse", "HEAD"])
    let originalObject = String(decoding: originalBlob, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let pinnedRepository = PinnedGitRepositoryDirectories(
        worktree: linkedPin, gitDirectory: gitPin, commonDirectory: commonPin)
    let runner = GitRunner(executable: original.git)
    let indexURL = gitPin.aliasURL.appendingPathComponent("index")
    let expectedIndexStamp = try await runner.metadataStamp(at: indexURL)
    let write = try await runner.updatePinnedIndex(
        in: pinnedRepository, expectedIndexStamp: expectedIndexStamp
    ) { _, _ in Data("100644 \(originalObject) 0\tpinned-copy.txt\0".utf8) }
    let originalLinkedIndex = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: ["GIT_INDEX_FILE": gitPin.aliasURL.appendingPathComponent("index").path],
        arguments: ["ls-files", "--stage"])
    let replacementMainIndex = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: [:], arguments: ["ls-files", "--stage"])

    #expect(
        String(decoding: originalRevision, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            == pinnedRevision.trimmingCharacters(in: .whitespacesAndNewlines))
    #expect(write.status == 0, Comment(rawValue: write.error))
    #expect(originalLinkedIndex.contains("pinned-copy.txt"))
    #expect(!replacementMainIndex.contains("pinned-copy.txt"))
    #expect(replacementMainIndex.contains("other.txt"))
    #expect(try directoryIdentity(at: commonPin.aliasURL) == commonPin.identity)
    #expect(try directoryIdentity(at: linkedPin.aliasURL) == linkedPin.identity)
}

@Test func gitRunnerWritesPinnedIndexAfterLockVerificationAndSurvivesRootSwap() async throws {
    let original = try GitFixture()
    let replacement = try GitFixture()
    let root = original.folder.url
    let moved = root.deletingLastPathComponent().appendingPathComponent("moved-\(UUID())", isDirectory: true)
    try Data("original\n".utf8).write(to: root.appendingPathComponent("target.txt"))
    try original.run(["add", "target.txt"])
    try original.run(["commit", "-m", "original"])
    let object = String(decoding: try original.runCapture(["rev-parse", "HEAD:target.txt"]), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let gitDirectory = root.appendingPathComponent(".git", isDirectory: true)
    let pin = try PinnedGitDirectory(
        at: gitDirectory, expectedIdentity: directoryIdentity(at: gitDirectory))
    let pinnedRepository = try pinRepository(
        worktree: root, gitDirectory: gitDirectory, commonDirectory: gitDirectory)

    try Data("replacement\n".utf8).write(to: replacement.folder.url.appendingPathComponent("target.txt"))
    try replacement.run(["add", "target.txt"])
    try replacement.run(["commit", "-m", "replacement"])
    let replacementIndexBefore = try replacement.runCapture(["ls-files", "--stage"])
    let replacementRoot = replacement.folder.url
    defer { try? FileManager.default.removeItem(at: moved) }

    let row = Data("100644 \(object) 0\tpinned-after-lock.txt\0".utf8)
    let runner = GitRunner(executable: original.git)
    let expectedIndexStamp = try await runner.metadataStamp(
        at: gitDirectory.appendingPathComponent("index"))
    let output = try await runner.updatePinnedIndex(
        in: pinnedRepository, expectedIndexStamp: expectedIndexStamp
    ) { processID, lockURL in
        guard GitIndexLockOwnership.inspect(processID: processID, lockURL: lockURL) == .owned else {
            throw WorkspaceFailure.unavailable("The test Git process did not own its index lock.")
        }
        try FileManager.default.moveItem(at: root, to: moved)
        try FileManager.default.moveItem(at: replacementRoot, to: root)
        return row
    }
    #expect(output.status == 0, Comment(rawValue: output.error))

    let pinnedIndex = try gitOutput(
        replacement.git, currentDirectory: root,
        environment: ["GIT_INDEX_FILE": pin.aliasURL.appendingPathComponent("index").path],
        arguments: ["ls-files", "--stage"])
    let replacementIndexAfter = try gitOutput(
        replacement.git, currentDirectory: root, environment: [:], arguments: ["ls-files", "--stage"])
    #expect(pinnedIndex.contains("pinned-after-lock.txt"))
    #expect(replacementIndexAfter == String(decoding: replacementIndexBefore, as: UTF8.self))
    #expect(!FileManager.default.fileExists(atPath: pin.aliasURL.appendingPathComponent("index.lock").path))
}

@Test func gitRunnerRejectsIndexChangeBetweenPreflightAndLockAndPreservesExternalEntry() async throws {
    let fixture = try GitFixture()
    try Data("committed\n".utf8).write(to: fixture.folder.url.appendingPathComponent("target.txt"))
    try fixture.run(["add", "target.txt"])
    try fixture.run(["commit", "-m", "initial"])
    try Data("external\n".utf8).write(to: fixture.folder.url.appendingPathComponent("external.txt"))

    let gitDirectory = fixture.folder.url.appendingPathComponent(".git", isDirectory: true)
    let indexURL = gitDirectory.appendingPathComponent("index")
    let repository = try pinRepository(
        worktree: fixture.folder.url, gitDirectory: gitDirectory, commonDirectory: gitDirectory)
    let wrapper = fixture.folder.url.appendingPathComponent("git-with-external-index-update")
    let realGit = fixture.git.path.replacingOccurrences(of: "'", with: "'\\''")
    let worktree = fixture.folder.url.path.replacingOccurrences(of: "'", with: "'\\''")
    let script = """
        #!/bin/sh
        for argument in "$@"; do
          if [ "$argument" = "update-index" ]; then
            env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_WORK_TREE \
              '\(realGit)' -C '\(worktree)' add -- external.txt || exit $?
            break
          fi
        done
        exec '\(realGit)' "$@"
        """
    try Data(script.utf8).write(to: wrapper)
    guard chmod(wrapper.path, 0o755) == 0 else {
        throw WorkspaceFailure.unavailable("The Git transaction test wrapper could not be prepared.")
    }

    let runner = GitRunner(executable: wrapper)
    let expectedIndexStamp = try await runner.metadataStamp(at: indexURL)
    let proposed = Data(
        "100644 0000000000000000000000000000000000000000 0\tnew.txt\0".utf8)
    await #expect(throws: WorkspaceFailure.self) {
        _ = try await runner.updatePinnedIndex(
            in: repository, expectedIndexStamp: expectedIndexStamp
        ) { _, _ in proposed }
    }

    let entries = String(decoding: try fixture.runCapture(["ls-files", "--stage"]), as: UTF8.self)
    #expect(entries.contains("external.txt"))
    #expect(!entries.contains("new.txt"))
    #expect(!FileManager.default.fileExists(atPath: indexURL.appendingPathExtension("lock").path))
}

@Test func gitRunnerLeavesAnotherProcessesIndexLockUntouched() async throws {
    let fixture = try GitFixture()
    try Data("committed\n".utf8).write(to: fixture.folder.url.appendingPathComponent("target.txt"))
    try fixture.run(["add", "target.txt"])
    try fixture.run(["commit", "-m", "initial"])
    let gitDirectory = fixture.folder.url.appendingPathComponent(".git", isDirectory: true)
    let pinnedRepository = try pinRepository(
        worktree: fixture.folder.url, gitDirectory: gitDirectory, commonDirectory: gitDirectory)
    let indexPath = gitDirectory.appendingPathComponent("index")
    let originalIndex = try Data(contentsOf: indexPath)
    let runner = GitRunner(executable: fixture.git)
    let expectedIndexStamp = try await runner.metadataStamp(at: indexPath)
    let lockURL = gitDirectory.appendingPathComponent("index.lock")
    let externalLock = Data("external lock owner".utf8)
    try externalLock.write(to: lockURL, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: lockURL) }

    await #expect(throws: WorkspaceFailure.self) {
        _ = try await runner.updatePinnedIndex(
            in: pinnedRepository, expectedIndexStamp: expectedIndexStamp
        ) { _, _ in Data("100644 0000000000000000000000000000000000000000 0\tnew.txt\0".utf8) }
    }

    #expect(try Data(contentsOf: lockURL) == externalLock)
    #expect(try Data(contentsOf: indexPath) == originalIndex)
}

@Test func gitRunnerRemovesItsOwnedIndexLockWhenPreparationFails() async throws {
    let fixture = try GitFixture()
    try Data("committed\n".utf8).write(to: fixture.folder.url.appendingPathComponent("target.txt"))
    try fixture.run(["add", "target.txt"])
    try fixture.run(["commit", "-m", "initial"])
    let gitDirectory = fixture.folder.url.appendingPathComponent(".git", isDirectory: true)
    let pin = try PinnedGitDirectory(
        at: gitDirectory, expectedIdentity: directoryIdentity(at: gitDirectory))
    let pinnedRepository = try pinRepository(
        worktree: fixture.folder.url, gitDirectory: gitDirectory, commonDirectory: gitDirectory)
    let indexPath = gitDirectory.appendingPathComponent("index")
    let originalIndex = try Data(contentsOf: indexPath)
    let runner = GitRunner(executable: fixture.git)
    let expectedIndexStamp = try await runner.metadataStamp(at: indexPath)

    await #expect(throws: WorkspaceFailure.self) {
        _ = try await runner.updatePinnedIndex(
            in: pinnedRepository, expectedIndexStamp: expectedIndexStamp
        ) { _, _ in throw WorkspaceFailure.stagingChanged }
    }

    #expect(!FileManager.default.fileExists(atPath: pin.aliasURL.appendingPathComponent("index.lock").path))
    #expect(try Data(contentsOf: indexPath) == originalIndex)
}

@Test func gitRunnerCancellationBeforeFirstIndexByteAbortsAndReleasesItsLock() async throws {
    let fixture = try GitFixture()
    try Data("committed\n".utf8).write(to: fixture.folder.url.appendingPathComponent("target.txt"))
    try fixture.run(["add", "target.txt"])
    try fixture.run(["commit", "-m", "initial"])
    let gitDirectory = fixture.folder.url.appendingPathComponent(".git", isDirectory: true)
    let pin = try PinnedGitDirectory(
        at: gitDirectory, expectedIdentity: directoryIdentity(at: gitDirectory))
    let pinnedRepository = try pinRepository(
        worktree: fixture.folder.url, gitDirectory: gitDirectory, commonDirectory: gitDirectory)
    let indexPath = gitDirectory.appendingPathComponent("index")
    let originalIndex = try Data(contentsOf: indexPath)
    let gitExecutable = fixture.git
    let runner = GitRunner(executable: gitExecutable)
    let expectedIndexStamp = try await runner.metadataStamp(at: indexPath)
    let startedPreparing = AsyncTestSignal()
    let update = Task {
        try await runner.updatePinnedIndex(
            in: pinnedRepository, expectedIndexStamp: expectedIndexStamp
        ) { _, _ in
            Task { await startedPreparing.signal() }
            Thread.sleep(forTimeInterval: 0.2)
            return Data("100644 0000000000000000000000000000000000000000 0\tnew.txt\0".utf8)
        }
    }

    await startedPreparing.wait()
    update.cancel()
    await #expect(throws: CancellationError.self) { _ = try await update.value }

    #expect(!FileManager.default.fileExists(atPath: pin.aliasURL.appendingPathComponent("index.lock").path))
    #expect(try Data(contentsOf: indexPath) == originalIndex)
}

@Test func gitRunnerFinishesIndexWriteAfterFirstByteBeforeReturningCancellation() async throws {
    let fixture = try GitFixture()
    try Data("committed\n".utf8).write(to: fixture.folder.url.appendingPathComponent("target.txt"))
    try fixture.run(["add", "target.txt"])
    try fixture.run(["commit", "-m", "initial"])
    let gitDirectory = fixture.folder.url.appendingPathComponent(".git", isDirectory: true)
    let repository = try pinRepository(
        worktree: fixture.folder.url, gitDirectory: gitDirectory, commonDirectory: gitDirectory)
    let object = String(
        decoding: try fixture.runCapture(["rev-parse", "HEAD:target.txt"]), as: UTF8.self
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    var batch = Data()
    for index in 0..<1_000 {
        batch.append(contentsOf: "100644 \(object) 0\tprepared-\(index).txt\0".utf8)
    }
    let record = batch
    let gitExecutable = fixture.git
    let runner = GitRunner(executable: gitExecutable)
    let expectedIndexStamp = try await runner.metadataStamp(
        at: repository.gitDirectory.aliasURL.appendingPathComponent("index"))
    let firstWrite = AsyncTestSignal()
    let update = Task {
        try await runner.updatePinnedIndex(
            in: repository,
            expectedIndexStamp: expectedIndexStamp,
            onFirstWrite: { Task { await firstWrite.signal() } },
            recordAfterLock: { _, _ in record })
    }

    await firstWrite.wait()
    update.cancel()
    let output = try await update.value
    let entries = try fixture.runCapture(["ls-files", "--stage"])

    #expect(output.status == 0, Comment(rawValue: output.error))
    #expect(String(decoding: entries, as: UTF8.self).contains("prepared-999.txt"))
    #expect(
        !FileManager.default.fileExists(
            atPath: repository.gitDirectory.aliasURL.appendingPathComponent("index.lock").path))
}

private actor AsyncTestSignal {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if signaled { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func signal() {
        signaled = true
        let currentWaiters = waiters
        waiters.removeAll(keepingCapacity: false)
        for waiter in currentWaiters { waiter.resume() }
    }
}

private func directoryIdentity(at url: URL) throws -> WorkspaceRootIdentity {
    var info = stat()
    guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
        throw WorkspaceFailure.unavailable("Expected a directory in the Git identity test.")
    }
    return WorkspaceRootIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
}

private func pinRepository(
    worktree: URL, gitDirectory: URL, commonDirectory: URL
) throws -> PinnedGitRepositoryDirectories {
    PinnedGitRepositoryDirectories(
        worktree: try PinnedGitDirectory(
            at: worktree, expectedIdentity: directoryIdentity(at: worktree)),
        gitDirectory: try PinnedGitDirectory(
            at: gitDirectory, expectedIdentity: directoryIdentity(at: gitDirectory)),
        commonDirectory: try PinnedGitDirectory(
            at: commonDirectory, expectedIdentity: directoryIdentity(at: commonDirectory)))
}

private func gitOutput(
    _ executable: URL, currentDirectory: URL, environment overrides: [String: String], arguments: [String]
) throws -> String {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectory
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
    process.environment = environment.merging(overrides) { _, value in value }
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw WorkspaceFailure.unavailable(
            "Pinned Git command failed: \(String(decoding: errorData, as: UTF8.self))")
    }
    return String(decoding: data, as: UTF8.self)
}
