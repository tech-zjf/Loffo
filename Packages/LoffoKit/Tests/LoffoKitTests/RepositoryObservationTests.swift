import CoreServices
import Foundation
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

@Test func eventStreamStopRequiresSuccessfulStart() {
    #expect(!StartedStream.requiresStop(started: false))
    #expect(StartedStream.requiresStop(started: true))
}

@Test @MainActor func completedStreamSetupReleasesItsStreamWhenOwnerDisappears() {
    let result = StartedStream(stream: nil, started: false)

    RepositoryObservation.finishStarting(result, owner: nil, token: UUID())

    #expect(result.isStopped)
}

@Test @MainActor func repositoryStreamSetupReportsReadinessFailure() async throws {
    let folder = try TemporaryFolder()
    let observation = RepositoryObservation(root: folder.url) { _, _ in
        StartedStream(stream: nil, started: false)
    }
    var statusChanges = 0
    observation.statusListeners[UUID()] = { statusChanges += 1 }

    await observation.startIfNeeded()
    await observation.waitForPendingSetup()

    #expect(statusChanges == 1)
    #expect(!observation.isActive)
}

@Test @MainActor func repositoryRootReplacementReportsReadinessChange() async throws {
    let folder = try TemporaryFolder()
    let observation = RepositoryObservation(root: folder.url)
    var statusChanges = 0
    observation.statusListeners[UUID()] = { statusChanges += 1 }
    let relay = RepositoryEventRelay(owner: observation, token: observation.startToken)

    relay.submit(.rescan, rootChanged: true)
    for _ in 0..<20 where statusChanges == 0 { await Task.yield() }

    #expect(statusChanges == 1)
    #expect(!observation.isActive)
}
