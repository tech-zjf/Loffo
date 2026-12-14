import Foundation
import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoFeatures

private actor TransientHistoryReader: WorkspaceHistoryReading {
    private(set) var offsets: [Int] = []
    private var mustFail = true

    func history(in root: URL, path: String) async throws -> [FileCommit] { [] }
    func fileHistory(in root: URL, path: String) async throws -> FileHistorySnapshot {
        FileHistorySnapshot(commits: [], revision: nil)
    }

    func repositoryHistory(in root: URL, revision: String?, offset: Int, limit: Int) async throws
        -> RepositoryHistoryPage
    {
        offsets.append(offset)
        #expect(offset == 0 ? revision == nil : revision == "fixed")
        if offset > 0, mustFail {
            mustFail = false
            throw WorkspaceFailure.unavailable("Temporary history failure")
        }
        let end = min(offset + limit, 65)
        let commits: [FileCommit] = (offset..<end).map { index in
            let parents: [String] = index == 64 ? [] : [String(index + 1)]
            return FileCommit(id: String(index), subject: "Commit \(index)", parents: parents)
        }
        let tracking =
            mustFail ? nil : RepositoryTracking(name: "origin/main", ahead: 1, behind: 3)
        return RepositoryHistoryPage(
            revision: "fixed", commits: commits, nextOffset: end, hasMore: end < 65,
            headCommit: "0", tracking: tracking)
    }
}

@Test(arguments: [false, true]) @MainActor
func repositoryGraphKeepsFailedPageCursorAndRecoversWithoutDuplicates(resume: Bool) async throws {
    let reader = TransientHistoryReader()
    let session = RepositoryHistorySession(
        workspace: reader, projectionWork: ProjectionWork(admission: WorkAdmission()))
    defer { session.reset() }
    let epoch = UUID()
    func load(reset: Bool = false, revalidate: Bool = false) async throws {
        session.load(
            in: URL(fileURLWithPath: "/"), epoch: epoch, reset: reset, revalidate: revalidate,
            isCurrent: { $0 == epoch }, isPresented: { true }, validateRoot: { _, _ in },
            handleFailure: { _, _, _ in false })
        let deadline = ContinuousClock.now + .seconds(5)
        while session.isLoading && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!session.isLoading)
    }
    try await load(reset: true)
    let original = session.snapshotID
    try #require(session.hasMore && session.commits.count == 30)
    try await load()
    #expect(session.error != nil && session.hasMore && session.commits.count == 30)
    if resume {
        session.suspend()
        try await load(reset: true, revalidate: true)
        #expect(session.snapshotID == original)
        #expect(session.error == nil && session.hasMore && session.commits.count == 30)
        #expect(session.tracking?.behind == 3)
    }
    try await load()
    #expect(session.error == nil && session.hasMore && session.commits.count == 60)
    try await load()
    #expect(!session.hasMore && session.error == nil)
    #expect(session.commits.map(\.id) == (0..<65).map(String.init))
    #expect(session.graphLayout.rows.count == 65)
    let offsets = await reader.offsets
    #expect(offsets == (resume ? [0, 30, 0, 30, 60] : [0, 30, 30, 60]))
}

@Test func gitGraphFindLocatesLoadedCommitsByReferenceAuthorSubjectAndFullID() throws {
    let first = String(repeating: "a", count: 40)
    let last = String(repeating: "b", count: 64)
    let commits = [
        FileCommit(id: first, subject: "修复历史记录", author: "Élodie"),
        FileCommit(id: last, subject: "修复预览", author: "Team"),
    ]
    let ref = RepositoryReference(name: "refs/heads/feature/阅读", targetCommit: last, kind: .localBranch)
    func matches(_ term: String) throws -> GitGraphMatches {
        try GitGraphMatches(query: term, commits: commits, references: [ref], head: first)
    }
    let both = try matches("修复")
    #expect(both.ids == [first, last])
    #expect(both.move(from: last, backwards: false) == first)
    #expect(both.move(from: first, backwards: true) == last)
    #expect(try matches("head").ids == [first])
    #expect(try matches(" ÉLODIE ").ids == [first])
    #expect(try matches("feature/阅读").ids == [last])
    #expect(try matches(last.uppercased()).ids == [last])
    #expect(try matches("missing").move(from: nil, backwards: true) == nil)
    #expect(try matches(" ").ids.isEmpty)
}
