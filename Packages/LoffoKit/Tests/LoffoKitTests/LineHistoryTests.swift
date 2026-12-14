import Foundation
import LoffoDiff
import LoffoDomain
import LoffoInfrastructure
import LoffoSyntax
import Testing

@testable import LoffoFeatures

struct LineHistoryTests {
    @Test func shallowBlameStopsAtBoundaryUntilDeepeningWithoutMovingHEAD() async throws {
        let source = try GitFixture()
        let root = source.folder.url
        let path = "行.txt"
        let file = root.appendingPathComponent(path)
        try Data("kept\nbefore\n".utf8).write(to: file)
        try source.run(["add", "--", path])
        try source.run(["commit", "-qm", "first"])
        let content = SnapshotText("kept\nafter\n")
        try Data(content.text.utf8).write(to: file)
        try source.run(["commit", "-qam", "boundary"])
        let clone = try TemporaryFolder()
        try source.run(["clone", "-q", "--depth=1", root.absoluteString, clone.url.path])
        let workspace = LocalWorkspace(gitExecutable: source.git)
        func lookup() async throws -> FileCommit? {
            try await workspace.lineHistory(in: clone.url, path: path, line: 1, content: content)
        }
        let boundary = try #require(try await lookup())
        #expect(boundary.subject == "boundary" && boundary.parents.isEmpty)
        try source.run(["-C", clone.url.path, "fetch", "--unshallow", "origin"])
        let original = try #require(try await lookup())
        #expect(original.subject == "first" && original.id != boundary.id)
        // The original commit is still in the object database. A fresh shallow boundary must
        // stop attribution even if a walk can read the older object without contacting a remote.
        try source.run(["-C", clone.url.path, "fetch", "--depth=1", "origin"])
        try source.run(["-C", clone.url.path, "cat-file", "-e", original.id])
        let shortened = try #require(try await lookup())
        #expect(shortened.id == boundary.id && shortened.parents.isEmpty)
    }

    @Test @MainActor func linePatchOpensInFocusedPaneAtThePreRenameRepositoryPath() async throws {
        let repo = try GitFixture()
        let root = repo.folder.url
        let old = "原名 [1].swift"
        let path = "新名.swift"
        let opened = root.appendingPathComponent("子目录")
        try FileManager.default.createDirectory(at: opened, withIntermediateDirectories: true)
        try Data("let first = 1\n".utf8).write(to: root.appendingPathComponent(old))
        try Data("let other = 2\n".utf8).write(to: opened.appendingPathComponent("Other.swift"))
        try repo.run(["add", "."])
        try repo.run(["commit", "-qm", "first"])
        try repo.run(["mv", "--", old, "子目录/" + path])
        try repo.run(["commit", "-qm", "move"])
        let model = WorkspaceModel(
            workspace: LocalWorkspace(gitExecutable: repo.git), syntax: TreeSyntax(), diff: LineDiff(),
            observer: FileWatchHub())
        await model.open(opened)
        defer { model.close() }
        model.select("Other.swift")
        let source = EditorDestination(path: path, kind: .source)
        model.openEditor(source, toSide: true)
        let reader = Task { await model.companionPane.load(source, model: model) }
        defer { reader.cancel() }
        for _ in 0..<300 where model.focusedPane.presentation == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let snapshot = try #require(model.focusedPane.presentation?.readingSnapshot)
        model.setFileHistoryPresented(true)
        let request = model.fileHistorySession.request
        let commit = try #require(try await model.lineHistory(for: source, line: 1, snapshot: snapshot))
        let patch = try #require(commit.patchDestination(parent: commit.parents.first, fallbackPath: path))
        #expect(patch.path == old && commit.subject == "first")
        model.setFileHistoryPresented(false)
        #expect(model.fileHistorySession.request != request)
        reader.cancel()
        await reader.value
        model.openEditor(patch, toSide: model.focusesSideEditor)
        await model.companionPane.load(patch, model: model)
        let value = try #require(model.focusedPane.presentation)
        #expect(value.text.contains("+let first = 1") && !value.text.contains("other"))
        #expect(model.focusesSideEditor && model.selected == "Other.swift" && !model.canReview)
    }

    @Test @MainActor func fileHistoryComparesOnlyTheChosenRevisionsAndPath() async throws {
        let repo = try GitFixture()
        let directory = repo.folder.url.appendingPathComponent("子")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = "[a].swift"
        let url = directory.appendingPathComponent(file)
        for value in ["first", "middle", "last", "first"] {
            try Data("\(value)\n".utf8).write(to: url)
            try Data("unrelated \(value)\n".utf8).write(to: directory.appendingPathComponent("a.swift"))
            try repo.run(["add", "."])
            try repo.run(["commit", "-qm", value])
        }
        try Data("dirty\n".utf8).write(to: url)
        let status = try repo.runCapture(["status", "--porcelain=v2", "-z"])
        let workspace = LocalWorkspace(gitExecutable: repo.git)
        let model = WorkspaceModel(
            workspace: workspace, syntax: TreeSyntax(), diff: LineDiff(), observer: FileWatchHub())
        await model.open(directory)
        defer { model.close() }
        let history = try await workspace.fileHistory(in: directory, path: file).commits
        try #require(history.count == 4)
        let base = history[3]
        let last = history[1]
        #expect(last.canCompare(with: base, in: history))
        #expect(!base.canCompare(with: base, in: history))
        #expect(!last.canCompare(with: base, in: [last]))
        let nfc = FileCommit(id: last.id, subject: "", repositoryPath: "é")
        let nfd = FileCommit(id: base.id, subject: "", repositoryPath: "e\u{301}")
        #expect(!nfc.canCompare(with: nfd, in: [nfc, nfd]))

        func compare(_ from: FileCommit, _ to: FileCommit) async throws -> String {
            let tab = try #require(to.patchDestination(parent: from.id, fallbackPath: file))
            #expect(tab.path == "子/[a].swift")
            model.openEditor(tab)
            await model.primaryPane.load(tab, model: model)
            #expect(model.focusedPane.scopeLabel == String(from.id.prefix(8)) + " → " + to.id.prefix(8))
            #expect(!model.canReview)
            return try #require(model.focusedPane.presentation?.text)
        }
        let patch = try await compare(base, last)
        #expect(patch.contains("-first") && patch.contains("+last"))
        #expect(!patch.contains("middle") && !patch.contains("dirty") && !patch.contains("unrelated"))
        let reversed = try await compare(last, base)
        #expect(reversed.contains("-last") && reversed.contains("+first"))
        #expect(try await compare(base, history[0]).isEmpty)
        let endpoint = FileCommit(id: last.id, subject: "", parents: [base.id])
        await #expect(throws: WorkspaceFailure.self) {
            try await workspace.commitPatch(in: directory, commit: endpoint, parent: base.id, path: "missing")
        }
        #expect(try repo.runCapture(["status", "--porcelain=v2", "-z"]) == status)
    }

    @Test func historyKeepsRawFileBytesInsideAnIndependentlyNormalizedFolder() async throws {
        let repo = try GitFixture()
        let root = repo.folder.url
        let opened = root.appendingPathComponent("cafe\u{301}")
        try FileManager.default.createDirectory(at: opened, withIntermediateDirectories: true)
        let name = "cafe\u{301}.swift"
        let fullPath = "café/" + name
        let text = "uncomposed\n"
        try repo.run(["config", "core.precomposeUnicode", "true"])
        for (path, content) in [(fullPath, text), ("café/café.swift", "other\n")] {
            try Data(content.utf8).write(to: root.appendingPathComponent("blob"))
            let oid = String(decoding: try repo.runCapture(["hash-object", "-w", "blob"]), as: UTF8.self)
                .trimmingCharacters(in: .newlines)
            try repo.runInput(
                ["update-index", "-z", "--index-info"], data: Data("100644 \(oid)\t\(path)\0".utf8))
            try repo.run(["commit", "-qm", content])
        }
        try Data(text.utf8).write(to: opened.appendingPathComponent(name))
        let git = LocalWorkspace(gitExecutable: repo.git)
        let history = try await git.history(in: opened, path: name)
        #expect(history.map(\.subject) == ["uncomposed"])
        let line = try #require(
            try await git.lineHistory(
                in: opened, path: name, line: 1, content: SnapshotText(text)))
        #expect(line.repositoryPath?.utf8.elementsEqual(fullPath.utf8) == true)
        #expect(line.id == history.first?.id)
        let comparison = try await git.baseline(in: opened, path: name, workingText: "dirty\n")
        #expect(comparison.before == text)
        try Data("café.swift -diff\n".utf8).write(to: opened.appendingPathComponent(".gitattributes"))
        try await git.validateComparison(in: opened, path: name)
        await #expect(throws: WorkspaceFailure.self) {
            try await git.validateComparison(in: opened, path: "café.swift")
        }
    }

    @Test func fileHistoryExcludesCommitsForDescendantsOfAPriorDirectory() async throws {
        let repo = try GitFixture()
        let base = repo.folder.url.appendingPathComponent("嵌套")
        let path = ":(top)*[1]"
        let location = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        try Data("nested\n".utf8).write(to: location.appendingPathComponent("child"))
        try repo.run(["add", "-A"])
        try repo.run(["commit", "-qm", "child only"])
        try FileManager.default.removeItem(at: location)
        try Data("file\n".utf8).write(to: location)
        try repo.run(["add", "-A"])
        try repo.run(["commit", "-qm", "file only"])
        let workspace = LocalWorkspace(gitExecutable: repo.git)
        let history = try await workspace.history(in: base, path: path)
        #expect(history.map(\.subject) == ["file only"])
        let commit = try #require(history.first)
        let repoPath = try #require(commit.repositoryPath)
        #expect(repoPath == "嵌套/" + path)
        let patch = try await workspace.commitPatch(
            in: base, commit: commit, parent: commit.parents.first, path: repoPath)
        #expect(patch.contains("+file") && !patch.contains("child"))
    }

    @Test(arguments: ["sha1", "sha256"])
    func followsRenamedUnicodePathFromSubfolderAndSeparatesUncommittedLines(format: String) async throws {
        let repo = try GitFixture(objectFormat: format)
        let root = repo.folder.url
        let directory = root.appendingPathComponent("项目")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let old = "项目/前身\t文件.swift"
        let name = "-路径 [1].swift"
        let renamed = "项目/" + name
        let original = "🐦 第一行\nunchanged\nsecond\nunmodified\nthird\nend"
        try Data(original.utf8).write(to: root.appendingPathComponent(old))
        try repo.run(["add", "--", old])
        try repo.run(["commit", "-qm", "first"])
        let base = try repo.runCapture(["rev-parse", "HEAD"])
        try repo.run(["mv", "--", old, renamed])
        let next = original.replacingOccurrences(of: "second", with: "changed")
        try Data(next.utf8).write(to: root.appendingPathComponent(renamed))
        try repo.run(["commit", "-qam", "rename"])
        let workspace = LocalWorkspace(gitExecutable: repo.git)
        let working = next.replacingOccurrences(of: "third", with: "uncommitted")
        try Data(working.utf8).write(to: root.appendingPathComponent(renamed))
        let status = try repo.runCapture(["status", "--porcelain=v2", "-z"])
        let content = SnapshotText(working)
        func lookup(_ line: Int) async throws -> FileCommit? {
            try await workspace.lineHistory(in: directory, path: name, line: line, content: content)
        }
        let first = try #require(try await lookup(1))
        #expect(first.id.utf8.elementsEqual(base.dropLast()))
        #expect(first.subject == "first" && first.author == "Loffo Test" && first.parents.isEmpty)
        #expect(first.repositoryPath?.utf8.elementsEqual(old.utf8) == true)
        let target = try #require(first.patchDestination(parent: first.parents.first, fallbackPath: name))
        #expect(target == EditorDestination(path: old, kind: .patch(commit: first.id, parent: nil)))
        let firstPatch = try await workspace.commitPatch(
            in: directory, commit: first, parent: nil, path: target.path)
        #expect(firstPatch.contains("+🐦 第一行") && !firstPatch.contains("uncommitted"))
        let newer = try #require(try await lookup(3))
        #expect(newer.subject == "rename" && newer.parents == [first.id])
        #expect(newer.repositoryPath?.utf8.elementsEqual(renamed.utf8) == true)
        let nextTarget = try #require(newer.patchDestination(parent: newer.parents.first, fallbackPath: name))
        #expect(
            nextTarget == EditorDestination(path: renamed, kind: .patch(commit: newer.id, parent: first.id)))
        let nextPatch = try await workspace.commitPatch(
            in: directory, commit: newer, parent: first.id, path: nextTarget.path)
        #expect(nextPatch.contains("+changed") && !nextPatch.contains("uncommitted"))
        #expect(try await lookup(5) == nil)
        #expect(try await lookup(6)?.id == first.id)
        #expect(try repo.runCapture(["status", "--porcelain=v2", "-z"]) == status)
    }

    @Test func newFilesAndInvalidInputsStayDistinct() async throws {
        let repo = try GitFixture()
        let root = repo.folder.url
        let workspace = LocalWorkspace(gitExecutable: repo.git)
        let file = root.appendingPathComponent("new.txt")
        let current = "é\n"
        try Data(current.utf8).write(to: file)
        func lookup(_ text: String, _ line: Int) async throws -> FileCommit? {
            try await workspace.lineHistory(
                in: root, path: "new.txt", line: line, content: SnapshotText(text))
        }
        #expect(try await lookup(current, 1) == nil)
        try repo.run(["commit", "--allow-empty", "-qm", "empty"])
        #expect(try await lookup(current, 1) == nil)
        try repo.run(["add", "new.txt"])
        #expect(try await lookup(current, 1) == nil)
        try repo.run(["commit", "-qm", "new"])
        await #expect(throws: WorkspaceFailure.self) { try await lookup(current, 0) }
        await #expect(throws: WorkspaceFailure.self) { try await lookup(current, 2) }
        // Swift considers the old and new strings equal. Git operates on distinct bytes.
        await #expect(throws: WorkspaceFailure.self) { try await lookup("e\u{301}\n", 1) }
        for contents in ["a\r\nb", "a\u{2028}b\nc"] {
            try Data(contents.utf8).write(to: file)
            await #expect(throws: WorkspaceFailure.self) { try await lookup(contents, 2) }
        }
    }

    @Test func fileAttributesAndPathBoundariesAreCheckedBeforeAttribution() async throws {
        let repo = try GitFixture()
        let root = repo.folder.url
        let workspace = LocalWorkspace(gitExecutable: repo.git)
        try Data("untouched\n".utf8).write(to: root.appendingPathComponent("fixture.txt"))
        try repo.run(["add", "fixture.txt"])
        try repo.run(["commit", "-qm", "base"])
        let attributes = root.appendingPathComponent(".gitattributes")
        try Data("*.txt filter=custom\n".utf8).write(to: attributes)
        do {
            _ = try await workspace.lineHistory(
                in: root, path: "fixture.txt", line: 1, content: SnapshotText("untouched\n"))
            Issue.record("A filtered file cannot be attributed from raw display bytes.")
        } catch WorkspaceFailure.unsupportedAttribute(let name) {
            #expect(name == "filter")
        }
        await #expect(throws: WorkspaceFailure.self) {
            try await workspace.lineHistory(
                in: root, path: "../fixture.txt", line: 1, content: SnapshotText("untouched\n"))
        }
    }
}
