import Foundation
import LoffoDomain
import Testing

@testable import LoffoFeatures

@Test @MainActor func workspaceRootSessionRejectsOpenResultsFromAnOlderEpoch() {
    let session = WorkspaceRootSession()
    let firstURL = URL(fileURLWithPath: "/tmp/first")
    let secondURL = URL(fileURLWithPath: "/tmp/second")
    session.request(firstURL)
    let obsoleteEpoch = session.epoch

    session.close()
    session.request(secondURL)

    #expect(session.displayedRoot == secondURL)
    #expect(session.root == nil)
    #expect(
        !session.publishOpened(
            OpenedWorkspaceRoot(url: firstURL, identity: WorkspaceRootIdentity(device: 1, inode: 1)),
            for: obsoleteEpoch))
    #expect(session.displayedRoot == secondURL)
    #expect(session.root == nil)
}

@Test @MainActor func workspaceRootSessionPublishesIdentityAndBoundsMissingRootRetries() {
    let session = WorkspaceRootSession()
    let root = URL(fileURLWithPath: "/tmp/project")
    session.request(root)
    let epoch = session.epoch
    let opened = OpenedWorkspaceRoot(
        url: root, identity: WorkspaceRootIdentity(device: 2, inode: 3))

    #expect(session.publishOpened(opened, for: epoch))
    #expect(session.root == root)
    #expect(session.rootIdentity == opened.identity)
    #expect(!session.recordMissingRootRetry())
    #expect(!session.recordMissingRootRetry())
    #expect(session.recordMissingRootRetry())

    session.confirmRootAvailable()
    #expect(!session.recordMissingRootRetry())
}
