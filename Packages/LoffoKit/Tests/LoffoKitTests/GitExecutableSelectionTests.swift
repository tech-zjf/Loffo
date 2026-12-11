import Foundation
import LoffoDiff
import LoffoDomain
import LoffoProcessing
import LoffoSyntax
import Testing

@testable import LoffoFeatures
@testable import LoffoInfrastructure

@Test func gitFallsBackAfterOneSharedCapabilityProbe() async throws {
    let folder = try TemporaryFolder()
    let probeLog = folder.url.appendingPathComponent("probes.log")
    let unsupported = try gitExecutableFixture(
        named: "unsupported-git", in: folder.url,
        script: """
            printf 'unsupported\\n' >> "$LOFFO_TEST_GIT_PROBES"
            exit 129
            """)
    let supported = try gitExecutableFixture(
        named: "supported-git", in: folder.url,
        script: """
            [ "$1" = --no-lazy-fetch ] && [ "$GIT_NO_LAZY_FETCH" = 1 ] || exit 90
            if [ "$#" = 2 ]; then
                printf 'supported\\n' >> "$LOFFO_TEST_GIT_PROBES"
                printf 'git version compatible\\n'
            else
                printf 'selected\\n'
            fi
            """)
    let runner = GitRunner(
        candidates: [unsupported, supported],
        environment: ["LOFFO_TEST_GIT_PROBES": probeLog.path, "GIT_NO_LAZY_FETCH": "0"])

    async let first = runner.run(["--version"], at: folder.url)
    async let second = runner.run(["--version"], at: folder.url)
    for output in try await [first, second] {
        #expect(output.status == 0)
        #expect(String(decoding: output.data, as: UTF8.self) == "selected\n")
    }
    #expect(try await runner.isAvailable())
    #expect(try String(contentsOf: probeLog, encoding: .utf8) == "unsupported\nsupported\n")
}

@Test func concurrentFolderOpensShareGitRedetectionWhileBackgroundReadsUseTheCachedMiss() async throws {
    let folder = try TemporaryFolder()
    let log = folder.url.appendingPathComponent("probes")
    let ready = folder.url.appendingPathComponent("ready")
    let git = try gitExecutableFixture(
        named: "git", in: folder.url,
        script: """
            printf 'probe\\n' >> "$PROBE_LOG"
            [ -f "$READY" ] || exit 129
            printf 'git version compatible\\n'
            """)
    let runner = GitRunner(
        candidates: [git], environment: ["PROBE_LOG": log.path, "READY": ready.path],
        probeTimeoutNanoseconds: 5_000_000_000)
    #expect(try await !runner.isAvailable())
    try Data().write(to: ready)
    #expect(try await !runner.isAvailable())
    async let first = runner.isAvailable(recheckIfMissing: true)
    async let second = runner.isAvailable(recheckIfMissing: true)
    let results = try await [first, second]
    #expect(results == [true, true])
    #expect(try await runner.isAvailable(recheckIfMissing: true))
    #expect(try String(contentsOf: log, encoding: .utf8) == "probe\nprobe\n")
}

@Test func transientGitCapabilityProbeFailureRemainsRetryable() async throws {
    let folder = try TemporaryFolder()
    let git = try gitExecutableFixture(named: "git", in: folder.url, script: "sleep 5")
    let runner = GitRunner(candidates: [git])

    do {
        _ = try await runner.isAvailable()
        Issue.record("A probe that exceeded its process budget must report an error")
    } catch let failure as WorkspaceFailure {
        guard case .unavailable(let reason) = failure else {
            Issue.record("Expected an explicit bounded-probe failure")
            return
        }
        #expect(reason.contains("time or output budget"))
    }

    try "#!/bin/sh\nprintf 'git version recovered\\n'".write(
        to: git, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: git.path)
    #expect(try await runner.isAvailable())
}

@Test func missingCompatibleGitPreservesBrowsingAndIdentifiesPartialRepositoryListings() async throws {
    let folder = try TemporaryFolder()
    let git = try gitExecutableFixture(named: "unsupported-git", in: folder.url, script: "exit 129")
    let workspace = LocalWorkspace(gitCandidates: [git], previewAdmission: WorkAdmission())
    let plain = folder.url.appendingPathComponent("plain", isDirectory: true)
    let repository = folder.url.appendingPathComponent("repository", isDirectory: true)
    for directory in [plain, repository] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data().write(to: directory.appendingPathComponent("file.txt"))
    }
    try FileManager.default.createDirectory(
        at: repository.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: false)

    let normal = try await workspace.files(in: plain)
    #expect(normal.files.map(\.path) == ["file.txt"])
    #expect(!normal.isLimited)
    #expect(normal.issue == nil)
    let limited = try await workspace.files(in: repository)
    #expect(limited.files.map(\.path) == ["file.txt"])
    #expect(limited.isLimited)
    #expect(limited.issue == .gitUnavailable)
    do {
        _ = try await workspace.changes(in: repository)
        Issue.record("Changes requires compatible Git")
    } catch let failure as WorkspaceFailure {
        #expect(failure.localizedDescription == WorkspaceFailure.gitUnavailable.localizedDescription)
    }
}

@Test func transientGitProbeFailureKeepsFoldersBrowsableAndRepositoriesLimited() async throws {
    let folder = try TemporaryFolder()
    let git = try gitExecutableFixture(named: "git", in: folder.url, script: "sleep 5")
    let plain = folder.url.appendingPathComponent("plain", isDirectory: true)
    let repository = folder.url.appendingPathComponent("repository", isDirectory: true)
    for root in [plain, repository] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data().write(to: root.appendingPathComponent("visible.txt"))
    }
    try FileManager.default.createDirectory(
        at: repository.appendingPathComponent(".git", isDirectory: true),
        withIntermediateDirectories: false)

    let workspace = LocalWorkspace(gitCandidates: [git], previewAdmission: WorkAdmission())
    let plainListing = try await workspace.files(in: plain)
    #expect(plainListing.files.map(\.path) == ["visible.txt"])
    #expect(!plainListing.isLimited && plainListing.issue == nil)

    let repositoryListing = try await workspace.files(in: repository)
    #expect(repositoryListing.files.map(\.path) == ["visible.txt"])
    #expect(repositoryListing.isLimited && repositoryListing.issue == .gitListingFailed)
}

@Test func failedGitListingFallsBackOnlyForFoldersWithoutRepositoryMetadata() async throws {
    let folder = try TemporaryFolder()
    let git = try gitExecutableFixture(
        named: "failing-git", in: folder.url,
        script: """
            if [ "$#" = 2 ] && [ "$1" = "--no-lazy-fetch" ] && [ "$2" = "--version" ]; then
                printf 'git version 2.40.0\\n'
                exit 0
            fi
            previous=""
            last=""
            for argument in "$@"; do previous="$last"; last="$argument"; done
            if [ "$previous" = "rev-parse" ] && [ "$last" = "--is-inside-work-tree" ]; then
                if [ -d .git ]; then printf 'true\\n'; else printf 'false\\n'; fi
                exit 0
            fi
            if [ "$last" = "." ]; then exit 1; fi
            exit 90
            """)
    let plain = folder.url.appendingPathComponent("plain", isDirectory: true)
    let repository = folder.url.appendingPathComponent("repository", isDirectory: true)
    for root in [plain, repository] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data().write(to: root.appendingPathComponent("visible.txt"))
    }
    try FileManager.default.createDirectory(
        at: repository.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: false)

    let workspace = LocalWorkspace(
        gitCandidates: [git], previewAdmission: WorkAdmission())
    let plainListing = try await workspace.files(in: plain)
    #expect(plainListing.files.map(\.path) == ["visible.txt"])
    #expect(!plainListing.isLimited && plainListing.issue == nil)

    let limitedListing = try await workspace.files(in: repository)
    #expect(limitedListing.files.map(\.path) == ["visible.txt"])
    #expect(limitedListing.isLimited && limitedListing.issue == .gitListingFailed)
}

@Test @MainActor func openingWithMissingGitKeepsFilesReadableAndReopeningFindsInstalledGit() async throws {
    let fixture = try GitFixture()
    let installs = try TemporaryFolder()
    let missing = installs.url.appendingPathComponent("git")
    let incompatible = try gitExecutableFixture(named: "old-git", in: installs.url, script: "exit 129")
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let path = "Reading.swift"
    let file = root.appendingPathComponent(path)
    try "let line = 1\n".write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["add", path])
    try fixture.run(["commit", "-m", "Baseline"])
    let edit = "let line = 2\n"
    try edit.write(to: file, atomically: true, encoding: .utf8)

    func launch() -> WorkspaceModel {
        WorkspaceModel(
            workspace: LocalWorkspace(
                gitCandidates: [incompatible, missing], previewAdmission: WorkAdmission()),
            syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
    }
    let latest = "let line = 3\n"
    do {
        let first = launch()
        defer { first.close() }
        // An ordinary folder must also open in the same session without a Git warning.
        let plain = try TemporaryFolder()
        try edit.write(to: plain.url.appendingPathComponent(path), atomically: true, encoding: .utf8)
        await first.open(plain.url)
        try #require(first.files.map(\.path) == [path])
        #expect(first.fileListingWarning == nil && first.error == nil)
        await first.open(root)
        try #require(first.files.map(\.path) == [path])
        #expect(first.fileListingWarning == WorkspaceFailure.gitUnavailable.localizedDescription)
        #expect(first.error == nil && !first.repositorySupportsChanges)
        first.select(path)
        for _ in 0..<400 where first.presentation?.text != edit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(first.presentation?.text == edit)
        try latest.write(to: file, atomically: true, encoding: .utf8)
        for _ in 0..<400 where first.presentation?.text != latest {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(first.presentation?.text == latest)
        first.setDiff(true)
        for _ in 0..<400 where first.changesError == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(first.changesError == WorkspaceFailure.gitUnavailable.localizedDescription)
        #expect(first.changesIndicator == .unavailable && !first.canReviewAfterUnifiedDraw)

        // Install the executable at the originally missing candidate and reopen this folder in the same window.
        try FileManager.default.createSymbolicLink(at: missing, withDestinationURL: fixture.git)
        await first.open(root)
        try #require(first.repositorySupportsChanges && first.fileListingWarning == nil)
        first.setDiff(true)
        for _ in 0..<400 where first.changedFiles.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try #require(first.changedFiles.map(\.path) == [path])
        first.select(path)
        for _ in 0..<400 where !first.canReviewAfterUnifiedDraw {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(
            first.presentation?.diff?.lines.contains { $0.kind == .added && $0.text == latest } == true)
        first.markReviewed()
        #expect(first.reviewed)
    }

    let relaunched = launch()
    defer { relaunched.close() }
    await relaunched.open(root)
    try #require(relaunched.fileListingWarning == nil && relaunched.repositorySupportsChanges)
    relaunched.setDiff(true)
    for _ in 0..<400 where relaunched.changedFiles.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    try #require(relaunched.changedFiles.map(\.path) == [path])
    relaunched.select(path)
    for _ in 0..<400 where !relaunched.canReviewAfterUnifiedDraw {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(
        relaunched.presentation?.diff?.lines.contains { $0.kind == .added && $0.text == latest } == true)
    relaunched.markReviewed()
    #expect(relaunched.reviewed)
}

private func gitExecutableFixture(named name: String, in folder: URL, script: String) throws -> URL {
    let executable = folder.appendingPathComponent(name)
    try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return executable
}
