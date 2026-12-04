import Foundation
import LoffoDiff
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

@Test(arguments: ["sha1", "sha256"])
func stagingComparisonUsesOnlyTheTwoSelectedVersions(format: String) async throws {
    let fixture = try GitFixture(objectFormat: format)
    let root = fixture.folder.url
    let folder = root.appendingPathComponent("Sources")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("  a\tb.swift")
    let path = "Sources/  a\tb.swift"
    func write(_ value: String) throws { try Data(value.utf8).write(to: file) }
    func show(_ spec: String) throws -> String {
        String(decoding: try fixture.runCapture(["show", spec]), as: UTF8.self)
    }
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: folder)
    try write("first\nsecond")  // No trailing newline.
    try fixture.run(["add", "--", path])
    let initial = try await workspace.stagingSnapshot(in: opened)
    let addition = try await workspace.stagingComparison(
        .staged, record: #require(initial.listing.records.first), in: initial)
    #expect(addition.before.isEmpty && addition.after == "first\nsecond")
    try fixture.run(["commit", "-m", "base"])
    try write("staged\nsecond")
    try fixture.run(["add", "--", path])
    try write("staged\nworking")
    let indexURL = root.appendingPathComponent(".git/index")
    let originalIndex = try Data(contentsOf: indexURL)
    let snapshot = try await workspace.stagingSnapshot(in: opened)
    let fileRecord = try #require(snapshot.listing.records.first)
    let staged = try await workspace.stagingComparison(.staged, record: fileRecord, in: snapshot)
    let unstaged = try await workspace.stagingComparison(.unstaged, record: fileRecord, in: snapshot)
    #expect(staged.before == (try show("HEAD:" + path)))
    #expect(staged.after == (try show(":" + path)))
    #expect(unstaged.before == staged.after && unstaged.after == "staged\nworking")
    let diff = LineDiff()
    for input in [staged, unstaged] {
        let result = try await diff.compare(before: input.before, after: input.after)
        #expect(result.added == 1 && result.removed == 1)
    }
    #expect(try Data(contentsOf: indexURL) == originalIndex)

    // Same commit on another branch must invalidate a row even if the index is byte-identical.
    let current = snapshot.version.branch
    try fixture.run(["branch", "other"])
    try fixture.run(["symbolic-ref", "HEAD", "refs/heads/other"])
    #expect(current != Data("refs/heads/other".utf8))
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.staged, record: fileRecord, in: snapshot)
    }
    let next = try await workspace.stagingSnapshot(in: opened)
    try fixture.run(["add", "--", path])
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.unstaged, record: fileRecord, in: next)
    }
}

@Test func stagingComparisonHandlesDeletionRecreationAndUntrackedFiles() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let file = root.appendingPathComponent("sample")
    try Data("base".utf8).write(to: file)
    try fixture.run(["add", "sample"])
    try fixture.run(["commit", "-m", "base"])
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: root)
    try FileManager.default.removeItem(at: file)
    let deleted = try await workspace.stagingSnapshot(in: opened)
    let row = try #require(deleted.listing.records.first)
    let removed = try await workspace.stagingComparison(.unstaged, record: row, in: deleted)
    #expect(removed.before == "base" && removed.after.isEmpty)
    try Data().write(to: file)
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.unstaged, record: row, in: deleted)
    }
    try fixture.run(["rm", "--cached", "--", "sample"])
    let stagedRemoval = try await workspace.stagingSnapshot(in: opened)
    let tracked = try #require(
        stagedRemoval.listing.records.first { if case .tracked = $0 { true } else { false } })
    let staged = try await workspace.stagingComparison(.staged, record: tracked, in: stagedRemoval)
    #expect(staged.before == "base" && staged.after.isEmpty)
    try Data("local copy".utf8).write(to: file)
    let local = try await workspace.stagingComparison(
        .unstaged, record: .untracked(path: Data("sample".utf8)), in: stagedRemoval)
    #expect(local.before.isEmpty && local.after == "local copy")
}

@Test func stagingComparisonUsesAttributesFromEachSelectedSide() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let path = "data.txt"
    let file = root.appendingPathComponent(path)
    let attrs = root.appendingPathComponent(".gitattributes")
    try Data("base".utf8).write(to: file)
    try fixture.run(["add", path])
    try fixture.run(["commit", "-m", "base"])
    try Data("staged".utf8).write(to: file)
    try fixture.run(["add", path])
    try Data("working".utf8).write(to: file)
    try Data("data.txt -diff\n".utf8).write(to: attrs)
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: root)
    let snapshot = try await workspace.stagingSnapshot(in: opened)
    let row = try #require(snapshot.listing.records.first { if case .tracked = $0 { true } else { false } })
    let staged = try await workspace.stagingComparison(.staged, record: row, in: snapshot)
    #expect(staged.before == "base" && staged.after == "staged")
    do {
        _ = try await workspace.stagingComparison(.unstaged, record: row, in: snapshot)
        Issue.record("The working-tree -diff attribute must limit unstaged comparison")
    } catch WorkspaceFailure.binary {}
    try fixture.run(["add", ".gitattributes"])
    try Data().write(to: attrs)
    let restricted = try await workspace.stagingSnapshot(in: opened)
    do {
        _ = try await workspace.stagingComparison(.staged, record: row, in: restricted)
        Issue.record("The staged -diff attribute must limit staged comparison")
    } catch WorkspaceFailure.binary {}
}

@Test func stagingComparisonRejectsStaleModesIgnoresAndObservationGeneration() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let tracked = root.appendingPathComponent("tracked")
    let local = Data("local".utf8)
    try Data("base".utf8).write(to: tracked)
    try fixture.run(["add", "tracked"])
    try fixture.run(["commit", "-m", "base"])
    try Data("working".utf8).write(to: tracked)
    try local.write(to: root.appendingPathComponent("local"))
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: root)
    let snapshot = try await workspace.stagingSnapshot(in: opened)
    let row = try #require(snapshot.listing.records.first { if case .tracked = $0 { true } else { false } })
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tracked.path)
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.unstaged, record: row, in: snapshot)
    }
    try Data("local\n".utf8).write(to: root.appendingPathComponent(".git/info/exclude"))
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.unstaged, record: .untracked(path: local), in: snapshot)
    }
    try Data().write(to: root.appendingPathComponent(".git/info/exclude"))
    workspace.invalidateRepositoryScans(in: opened.url)
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.unstaged, record: .untracked(path: local), in: snapshot)
    }
}

@Test func stagingComparisonKeepsRenameSourcesAndRefusesUnavailableObjects() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let old = "old\tname"
    let new = "new\nname"
    let content = "unchanged first\nunchanged second\noriginal ending\n"
    let stagedText = content + "added when staged\n"
    try Data(content.utf8).write(to: root.appendingPathComponent(old))
    try fixture.run(["add", "--", old])
    try fixture.run(["commit", "-m", "base"])
    try fixture.run(["mv", "--", old, new])
    try Data(stagedText.utf8).write(to: root.appendingPathComponent(new))
    try fixture.run(["add", "--", new])
    try Data("working".utf8).write(to: root.appendingPathComponent(new))
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: root)
    let snapshot = try await workspace.stagingSnapshot(in: opened)
    let row = try #require(snapshot.listing.records.first)
    guard case .tracked(_, let original, .renamed, .modified, _, let object?, _, _) = row else {
        Issue.record("Git must recognize a staged rename with an additional unstaged edit")
        return
    }
    #expect(original == Data(old.utf8))
    let staged = try await workspace.stagingComparison(.staged, record: row, in: snapshot)
    let unstaged = try await workspace.stagingComparison(.unstaged, record: row, in: snapshot)
    #expect(staged.before == content && staged.after == stagedText)
    #expect(unstaged.before == stagedText && unstaged.after == "working")
    let loose = root.appendingPathComponent(".git/objects").appendingPathComponent(
        String(object.id.prefix(2))
    )
    .appendingPathComponent(String(object.id.dropFirst(2)))
    try FileManager.default.removeItem(at: loose)
    do {
        _ = try await workspace.stagingComparison(.staged, record: row, in: snapshot)
        Issue.record("A missing staged blob must not be interpreted as an empty side")
    } catch WorkspaceFailure.unavailable(let reason) {
        #expect(reason == "The baseline object is not available locally.")
    }
}

@Test(arguments: [true, false])
func reviewAndStagingFollowFileDirectoryReplacements(fileBecomesDirectory: Bool) async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let node = root.appendingPathComponent("module")
    let nested = "module/reader.swift"
    let oldPath = fileBecomesDirectory ? "module" : nested
    let newPath = fileBecomesDirectory ? nested : "module"
    let old = root.appendingPathComponent(oldPath)
    let new = root.appendingPathComponent(newPath)
    let manager = FileManager.default
    try manager.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    let original = "let committed = 1\n"
    let replacement = "let replacement = 2\n"
    try Data(original.utf8).write(to: old)
    try fixture.run(["add", "--", oldPath])
    try fixture.run(["commit", "-qm", "base"])
    try manager.removeItem(at: node)
    try manager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(replacement.utf8).write(to: new)
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let opened = try await workspace.openRoot(at: root)
    let snapshot = try await workspace.stagingSnapshot(in: opened)
    let index = root.appendingPathComponent(".git/index")
    let indexBytes = try Data(contentsOf: index)
    let deletion = try #require(
        snapshot.listing.records.first { if case .tracked = $0 { true } else { false } })
    let gone = try await workspace.stagingComparison(.unstaged, record: deletion, in: snapshot)
    #expect(gone.before == original && gone.after.isEmpty)
    let added = try await workspace.stagingComparison(
        .unstaged, record: .untracked(path: Data(newPath.utf8)), in: snapshot)
    #expect(added.before.isEmpty && added.after == replacement)
    let changes = try await workspace.changes(in: root)
    #expect(changes.files.first { $0.path == oldPath }?.changeKind == .deleted)
    for (path, before, after) in [(oldPath, original, ""), (newPath, "", replacement)] {
        let working = try await workspace.read(in: root, path: path, allowMissing: path == oldPath)
        let review = try await workspace.baseline(in: root, path: path, workingText: working.text)
        #expect(review.before == before && review.after == after)
    }
    await #expect(throws: (any Error).self) {
        try await workspace.read(in: root, path: oldPath, allowMissing: false)
    }
    #expect(try Data(contentsOf: index) == indexBytes)

    // An external editor restores this path as a real, zero-byte file.
    try manager.removeItem(at: node)
    try manager.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: old)
    await #expect(throws: WorkspaceFailure.self) {
        try await workspace.stagingComparison(.unstaged, record: deletion, in: snapshot)
    }
}
