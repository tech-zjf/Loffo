import Foundation
import LoffoDomain
import LoffoProcessing
import Testing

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
    #expect(limited.issue == .gitListingFailed)
}

private func gitExecutableFixture(named name: String, in folder: URL, script: String) throws -> URL {
    let executable = folder.appendingPathComponent(name)
    try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return executable
}
