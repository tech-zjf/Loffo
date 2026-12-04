import Foundation
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

@Test(arguments: ["sha1", "sha256"])
func stagingRecordsPreserveBothVersionsAndRespectTheOpenedFolder(format: String) async throws {
    let fixture = try GitFixture(objectFormat: format)
    let root = fixture.folder.url
    let area = root.appendingPathComponent("src")
    try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
    let file = area.appendingPathComponent("partial.txt")
    let relative = Data("src/partial.txt".utf8)
    let runner = GitRunner(executable: fixture.git)
    let indexURL = root.appendingPathComponent(".git/index")
    func oid(_ spec: String) throws -> String {
        String(decoding: try fixture.runCapture(["rev-parse", spec]), as: UTF8.self)
            .trimmingCharacters(in: .newlines)
    }
    try Data("base\n".utf8).write(to: file)
    try fixture.run(["add", "."])
    let base = StagingRecord.Object(mode: 0o100644, id: try oid(":src/partial.txt"))
    let initial = try await runner.stagingListing(at: area, capturedCommit: nil)
    #expect(
        initial.records == [
            .tracked(
                path: relative, originalPath: nil, staged: .added, unstaged: .unchanged,
                head: nil, index: base, worktreeMode: 0o100644, submodule: "N...")
        ])
    try fixture.run(["commit", "-m", "base"])
    let head = try oid("HEAD")
    try Data("staged\n".utf8).write(to: file)
    try fixture.run(["add", "src/partial.txt"])
    let staged = StagingRecord.Object(mode: 0o100644, id: try oid(":src/partial.txt"))
    // All net changes to this tracked file cancel; both staging dimensions still exist.
    try Data("base\n".utf8).write(to: file)
    try Data("global-ignore\n".utf8).write(to: root.appendingPathComponent("ignore-rules"))
    try fixture.run(["config", "core.excludesFile", root.appendingPathComponent("ignore-rules").path])
    try Data("local-ignore\n".utf8).write(to: root.appendingPathComponent(".git/info/exclude"))
    try Data("filtered.bin filter=external\n".utf8).write(to: root.appendingPathComponent(".gitattributes"))
    for name in ["src/  new\tfile", "src/global-ignore", "src/local-ignore", "src/filtered.bin", "outside"] {
        try Data("content\n".utf8).write(to: root.appendingPathComponent(name))
    }
    let originalIndex = try Data(contentsOf: indexURL)
    let result = try await runner.stagingListing(at: area, capturedCommit: head)
    #expect(result.hasFilteredPaths)
    #expect(result.records.count == 2)
    #expect(
        result.records.contains(
            .tracked(
                path: relative, originalPath: nil, staged: .modified, unstaged: .modified,
                head: base, index: staged, worktreeMode: 0o100644, submodule: "N...")))
    #expect(result.records.contains(.untracked(path: Data("src/  new\tfile".utf8))))
    #expect(try Data(contentsOf: indexURL) == originalIndex)
}

@Test func stagingRecordsFindFilteredDeletionsAndKeepLinkedIndexesSeparate() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url.resolvingSymlinksInPath()
    let neighbor = try TemporaryFolder()
    let linked = neighbor.url.appendingPathComponent("linked")
    try Data("private.bin filter=external\n".utf8).write(to: root.appendingPathComponent(".gitattributes"))
    for path in ["private.bin", "read.txt"] {
        try Data("base\n".utf8).write(to: root.appendingPathComponent(path))
    }
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-m", "base"])
    let head = String(decoding: try fixture.runCapture(["rev-parse", "HEAD"]), as: UTF8.self)
        .trimmingCharacters(in: .newlines)
    try fixture.run(["worktree", "add", "-b", "linked", linked.path, head])
    try fixture.run(["rm", "private.bin"])
    try Data("unstaged\n".utf8).write(to: root.appendingPathComponent("read.txt"))
    try Data("linked staged\n".utf8).write(to: linked.appendingPathComponent("read.txt"))
    try fixture.run(["-C", linked.path, "add", "read.txt"])
    let runner = GitRunner(executable: fixture.git)
    let primary = try await runner.stagingListing(at: root, capturedCommit: head)
    #expect(primary.hasFilteredPaths)
    let other = try await runner.stagingListing(at: linked, capturedCommit: head)
    #expect(other.hasFilteredPaths)
    guard case .tracked(_, _, .unchanged, .modified, let base, let index, _, _) = primary.records.first,
        case .tracked(_, _, .modified, .unchanged, let linkedBase, let linkedIndex, _, _) = other.records
            .first
    else {
        Issue.record("Each worktree must use its own captured index")
        return
    }
    #expect(primary.records.count == 1 && other.records.count == 1)
    #expect(base == index && base == linkedBase && index != linkedIndex)
}

@Test func stagingParserKeepsRawPathIdentityAndRejectsIncompleteRecords() throws {
    let paths = [Data("é".utf8), Data("e\u{301}".utf8), Data([0xFF, 0x09, 0x0A])]
    var bytes = Data("# future-header value\0".utf8)
    for path in paths {
        bytes.append(contentsOf: "? ".utf8)
        bytes.append(path)
        bytes.append(0)
    }
    #expect(try GitStagingRecords.decode(bytes, objectIDLength: 40) == paths.map { .untracked(path: $0) })
    for broken in [
        Data("1 MM N...\0".utf8), Data("? unfinished".utf8), Data("? \0".utf8), Data("x unknown\0".utf8),
    ] {
        #expect(throws: WorkspaceFailure.self) { try GitStagingRecords.decode(broken, objectIDLength: 40) }
    }
    let tooMany = Data(String(repeating: "? a\0", count: 20_001).utf8)
    do {
        _ = try GitStagingRecords.decode(tooMany, objectIDLength: 40)
        Issue.record("Over-budget status must fail without returning a partial list")
    } catch WorkspaceFailure.tooLarge {}
}

@Test(arguments: ["sha1", "sha256"])
func reviewShowsOnlyNetWorktreeChangesWhenTheIndexHoldsAnotherVersion(objectFormat: String) async throws {
    let fixture = try GitFixture(objectFormat: objectFormat)
    let root = fixture.folder.url
    let active = root.appendingPathComponent("Active.swift")
    let reverted = root.appendingPathComponent("Reverted.swift")
    let index = root.appendingPathComponent(".git/index")
    let original = "let value = 1\n"
    let staged = "let value = 2\n"
    let working = "let value = 3\n"
    for file in [active, reverted] { try Data(original.utf8).write(to: file) }
    try fixture.run(["add", "Active.swift", "Reverted.swift"])
    try fixture.run(["commit", "-m", "baseline"])
    for file in [active, reverted] { try Data(staged.utf8).write(to: file) }
    try fixture.run(["add", "Active.swift", "Reverted.swift"])
    try Data(original.utf8).write(to: reverted)
    try Data(working.utf8).write(to: active)
    let before = try Data(contentsOf: index)
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let listing = try await workspace.changes(in: root)
    #expect(listing.files.map(\.path) == ["Active.swift"])
    let diff = try await workspace.baseline(in: root, path: "Active.swift", workingText: working)
    #expect(diff.before == original && diff.after == working && diff.revision == listing.revision)
    #expect(try Data(contentsOf: index) == before)
}
