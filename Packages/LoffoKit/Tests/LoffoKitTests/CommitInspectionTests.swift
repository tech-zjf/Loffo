import Foundation
import LoffoDomain
import LoffoInfrastructure
import Testing

@testable import LoffoFeatures

@Test func inspectorUsesCommittedObjectsAndTheChosenMergeParent() async throws {
    let fixture = try GitFixture()
    let root = fixture.folder.url
    let workspace = LocalWorkspace(gitExecutable: fixture.git)
    let path = "改动 [x]\t.swift"
    let file = root.appendingPathComponent(path)
    try "base\n".write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "root"])
    try fixture.run(["branch", "-M", "main"])
    try fixture.run(["switch", "-c", "topic"])
    try "topic\n".write(to: file, atomically: true, encoding: .utf8)
    try fixture.run(["commit", "-qam", "topic"])
    try fixture.run(["switch", "main"])
    try Data([0, 1, 0, 2]).write(to: root.appendingPathComponent("image.bin"))
    try fixture.run(["add", "."])
    try fixture.run(["commit", "-qm", "binary"])
    try fixture.run(["merge", "--no-ff", "-m", "merge topic", "topic"])
    try "dirty\n".write(to: file, atomically: true, encoding: .utf8)
    let page = try await workspace.repositoryHistory(in: root, revision: nil, offset: 0, limit: 20)
    let merge = try #require(page.commits.first { $0.subject == "merge topic" })
    try #require(merge.parents.count == 2)
    let first = try await workspace.inspectCommit(in: root, commit: merge, parent: merge.parents[0])
    #expect(first.files.map(\.path) == [path])
    #expect(first.files.first?.added == 1 && first.files.first?.removed == 1)
    #expect(first.author.contains("Loffo Test") && first.message == "merge topic")
    let other = try await workspace.inspectCommit(in: root, commit: merge, parent: merge.parents[1])
    #expect(other.files.map(\.path) == ["image.bin"] && other.files.first?.added == nil)
    let patch = try await workspace.commitPatch(in: root, commit: merge, parent: merge.parents[0], path: path)
    #expect(patch.contains("-base\n+topic\n") && !patch.contains("dirty"))
    let display = try CommitPatchPresentation.make(patch)
    #expect(display.rows?.contains { $0.line?.kind == .added && $0.line?.newNumber == 1 } == true)
    let oldest = try #require(page.commits.first { $0.parents.isEmpty })
    let initial = try await workspace.inspectCommit(in: root, commit: oldest, parent: nil)
    #expect(initial.files.first?.added == 1 && initial.files.first?.removed == 0)
}

@Test func graphSeparatesIncomingAndOutgoingUsingTheConfiguredUpstream() async throws {
    let fixture = try GitFixture()
    try fixture.run(["commit", "--allow-empty", "-qm", "common"])
    try fixture.run(["branch", "-M", "topic"])
    try fixture.run(["switch", "-c", "server"])
    try fixture.run(["commit", "--allow-empty", "-qm", "incoming"])
    try fixture.run(["update-ref", "refs/remotes/origin/review", "HEAD"])
    try fixture.run(["remote", "add", "origin", "."])
    try fixture.run(["switch", "topic"])
    try fixture.run(["branch", "--set-upstream-to", "origin/review"])
    try fixture.run(["commit", "--allow-empty", "-qm", "outgoing"])
    let service = LocalWorkspace(gitExecutable: fixture.git)
    func page(_ direction: TrackingDirection?) async throws -> RepositoryHistoryPage {
        try await service.repositoryHistory(
            in: fixture.folder.url, revision: nil, offset: 0, limit: 10,
            filter: RepositoryHistoryFilter(direction: direction))
    }
    let all = try await page(nil)
    #expect(all.tracking?.name == "origin/review" && all.tracking?.ahead == 1 && all.tracking?.behind == 1)
    let incoming = try await page(.incoming)
    let outgoing = try await page(.outgoing)
    #expect(incoming.commits.map(\.subject) == ["incoming"])
    #expect(outgoing.commits.map(\.subject) == ["outgoing"])
    try fixture.run(["switch", "--detach"])
    let detached = try await page(nil)
    #expect(detached.tracking == nil)
}

@Test func graphCarriesExclusiveAncestryAcrossPagesAndStopsAtCommonParents() throws {
    var graph = CommitGraphLayout(head: "local", upstream: "remote")
    try graph.append([
        FileCommit(id: "other", subject: "", parents: ["base"]),
        FileCommit(id: "remote", subject: "", parents: ["incoming", "base"]),
    ])
    try graph.append([
        FileCommit(id: "local", subject: "", parents: ["base"]),
        FileCommit(id: "incoming", subject: "", parents: ["base"]), FileCommit(id: "base", subject: ""),
    ])
    #expect(graph.rows["local"]?.direction == .outgoing)
    #expect(graph.rows["remote"]?.direction == .incoming)
    #expect(graph.rows["incoming"]?.direction == .incoming)
    #expect(graph.rows["base"]?.direction == nil && graph.rows["other"]?.direction == nil)
}
