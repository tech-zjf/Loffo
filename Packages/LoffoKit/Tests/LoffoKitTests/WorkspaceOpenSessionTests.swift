import Foundation
import Testing

@testable import LoffoFeatures

@Test @MainActor func workspaceOpenSessionCancelsRetiredAttemptAndKeepsNewEpoch() async {
    let session = WorkspaceOpenSession()
    let retiredEpoch = UUID()
    let currentEpoch = UUID()
    session.begin(epoch: retiredEpoch)
    let retiredTask = Task<Void, Never> {
        do { try await Task.sleep(for: .seconds(30)) } catch {}
    }
    session.install(retiredTask, for: retiredEpoch)

    session.begin(epoch: currentEpoch)
    session.finish(for: retiredEpoch)

    #expect(retiredTask.isCancelled)
    #expect(session.isOpening(epoch: currentEpoch))
    #expect(!session.isOpening(epoch: retiredEpoch))
    session.cancel()
    #expect(!session.isOpening)
}

@Test @MainActor func workspaceOpenSessionBoundsInitialListingRestartsAndSchedulesFollowup() {
    let session = WorkspaceOpenSession()
    let epoch = UUID()
    let capturedListing = UUID()
    let changedListing = UUID()
    session.begin(epoch: epoch)

    #expect(
        session.shouldRestartInitialListing(
            for: epoch, after: capturedListing, currentGeneration: changedListing))
    #expect(
        session.shouldRestartInitialListing(
            for: epoch, after: capturedListing, currentGeneration: changedListing))
    #expect(
        !session.shouldRestartInitialListing(
            for: epoch, after: capturedListing, currentGeneration: changedListing))
    #expect(
        session.needsFollowupListing(
            for: epoch, capturedGeneration: capturedListing, currentGeneration: changedListing))
}

@Test @MainActor func workspaceOpenSessionSeparatesStructuralAndContentChanges() {
    let session = WorkspaceOpenSession()
    let epoch = UUID()
    let listing = UUID()
    session.begin(epoch: epoch)
    session.noteStructuralChange(during: epoch)
    #expect(
        session.shouldRestartInitialListing(
            for: epoch, after: listing, currentGeneration: listing))
    session.beginInitialListing(for: epoch)
    session.noteContentChange(during: epoch)

    #expect(session.hasContentChanges(for: epoch))
    #expect(
        !session.needsFollowupListing(
            for: epoch, capturedGeneration: listing, currentGeneration: listing))
    #expect(!session.hasContentChanges(for: UUID()))
}
