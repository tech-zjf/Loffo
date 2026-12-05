import Foundation
import LoffoDomain
import LoffoInfrastructure
import LoffoProcessing
import Testing

@testable import LoffoDocument

@Test func retainedByteLedgerRejectsOvercommitAndReleasesLeases() async throws {
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 16)
    var lease: RetainedByteLease? = try await ledger.retain(bytes: 16, category: .snapshot)
    #expect(lease != nil)
    #expect(await ledger.estimatedBytes == 16)
    #expect(await ledger.reservationCount == 1)

    do {
        _ = try await ledger.retain(bytes: 1, category: .snapshot)
        Issue.record("Expected the retained storage budget to reject an overcommit")
    } catch let failure as WorkspaceFailure {
        #expect(failure.localizedDescription.contains("memory budget is full"))
    }

    lease = nil
    for _ in 0..<100 where await ledger.reservationCount > 0 { await Task.yield() }
    #expect(await ledger.estimatedBytes == 0)
    #expect(await ledger.reservationCount == 0)
}

@Test func releasingSnapshotLeaseMakesItsBudgetAvailableImmediately() async throws {
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 16)
    var lease: RetainedByteLease? = try await ledger.retain(bytes: 16, category: .snapshot)
    #expect(lease != nil)

    lease = nil
    #expect(await ledger.estimatedBytes == 0)
    let replacement = try await ledger.retain(bytes: 16, category: .snapshot)
    #expect(await ledger.estimatedBytes == 16)
    withExtendedLifetime(replacement) {}
}

@Test func retainedByteLedgerKeepsAggregateExactAcrossReconciliationAndRelease() async throws {
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 64)
    var first: RetainedByteLease? = try await ledger.retain(bytes: 24, category: .snapshot)
    var second: RetainedByteLease? = try await ledger.retain(bytes: 32, category: .snapshot)
    #expect(second != nil)
    #expect(await ledger.estimatedBytes == 56)

    try await ledger.reconcile(try #require(first), to: 8)
    #expect(await ledger.estimatedBytes == 40)
    #expect(await ledger.estimatedBytes(in: .snapshot) == 40)

    first = nil
    for _ in 0..<100 where await ledger.reservationCount != 1 { await Task.yield() }
    #expect(await ledger.estimatedBytes == 32)

    second = nil
    for _ in 0..<100 where await ledger.reservationCount > 0 { await Task.yield() }
    #expect(await ledger.estimatedBytes == 0)
    #expect(await ledger.estimatedBytes(in: .snapshot) == 0)
}

@Test func retainedByteLedgerSeparatesSnapshotAndBaselineCategories() async throws {
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 64)
    let snapshot = try await ledger.retain(bytes: 24, category: .snapshot)
    let baseline = try await ledger.retain(bytes: 32, category: .baseline)

    #expect(await ledger.estimatedBytes == 56)
    #expect(await ledger.estimatedBytes(in: .snapshot) == 24)
    #expect(await ledger.estimatedBytes(in: .baseline) == 32)
    #expect(await ledger.reservationCount(in: .snapshot) == 1)
    #expect(await ledger.reservationCount(in: .baseline) == 1)
    let captured = await ledger.metrics
    #expect(captured.estimatedBytes == 56)
    #expect(captured.reservationCount == 2)
    #expect(captured.snapshotBytes == 24)
    #expect(captured.snapshotReservations == 1)
    #expect(captured.baselineBytes == 32)
    #expect(captured.baselineReservations == 1)

    try await ledger.reconcile(baseline, to: 16)
    #expect(await ledger.estimatedBytes == 40)
    #expect(await ledger.estimatedBytes(in: .baseline) == 16)
    #expect(await ledger.metrics.estimatedBytes == 40)
    withExtendedLifetime((snapshot, baseline)) {}
}

@Test func retainedByteLedgerRejectsCrossLedgerLeaseReconciliation() async throws {
    let firstLedger = RetainedByteLedger(maximumEstimatedBytes: 32)
    let secondLedger = RetainedByteLedger(maximumEstimatedBytes: 32)
    let lease = try await firstLedger.retain(bytes: 24, category: .baseline)

    await #expect(throws: WorkspaceFailure.self) { try await secondLedger.reconcile(lease, to: 8) }
    #expect(await firstLedger.estimatedBytes == 24)
    #expect(await secondLedger.estimatedBytes == 0)
    withExtendedLifetime(lease) {}
}

@Test func documentReadReservesSnapshotBudgetBeforeQueuedFileIO() async throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("queued.txt")
    try "queued read\n".write(to: file, atomically: true, encoding: .utf8)

    let io = BoundedIO(concurrency: 1)
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 8 * 1_024 * 1_024)
    let store = DocumentStore(io: io, retainedBytes: ledger)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let blocker = Task {
        try await io.run {
            signalEntered.yield()
            release.wait()
        }
    }
    var iterator = entered.makeAsyncIterator()
    _ = await iterator.next()

    let pending = Task { try await store.read(file) }
    for _ in 0..<300 where await io.queuedOperationCount == 0 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await io.queuedOperationCount == 1)
    #expect(await ledger.reservationCount == 1)
    #expect(await ledger.estimatedBytes > 0)

    pending.cancel()
    await #expect(throws: CancellationError.self) { try await pending.value }
    for _ in 0..<100 where await ledger.reservationCount > 0 { await Task.yield() }
    #expect(await ledger.reservationCount == 0)

    release.signal()
    _ = try await blocker.value
}

@Test func documentReadRejectsSharedBudgetOvercommitBeforeFileIO() async throws {
    let folder = try TemporaryFolder()
    let file = folder.url.appendingPathComponent("budget.txt")
    try "read must not start\n".write(to: file, atomically: true, encoding: .utf8)

    let required = TextLimits.maximumIndexedBytes(forUTF8ByteCount: TextLimits.bytes)
    let ledger = RetainedByteLedger(maximumEstimatedBytes: required + 64)
    let otherWindowSnapshot = try await ledger.retain(bytes: 65, category: .snapshot)
    let io = BoundedIO(concurrency: 1)
    let store = DocumentStore(io: io, retainedBytes: ledger)

    await #expect(throws: WorkspaceFailure.self) { try await store.read(file) }
    #expect(io.operationCount == 0)
    #expect(await io.queuedOperationCount == 0)
    #expect(await ledger.estimatedBytes == 65)
    #expect(await ledger.reservationCount == 1)
    withExtendedLifetime(otherWindowSnapshot) {}
}

@Test func documentCacheEvictionKeepsVisibleReadingStorageReserved() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("reader.txt")
    try Data("visible text\n".utf8).write(to: file)

    // DocumentStore reserves for its full bounded read before IO, then reconciles the lease
    // down to the small snapshot after decoding.
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 3 * 1_024 * 1_024)
    let store = DocumentStore(io: BoundedIO(), retainedBytes: ledger)
    var snapshot: TextSnapshot? = try await store.read(file)
    let expectedBytes = snapshot?.estimatedCacheBytes ?? -1
    var presentation: CodePresentation? = snapshot.map { CodePresentation(reading: $0) }
    snapshot = nil
    await store.discardCachedSnapshots()
    #expect(await ledger.estimatedBytes == expectedBytes)
    #expect(presentation?.text == "visible text\n")

    presentation = nil
    for _ in 0..<100 where await ledger.reservationCount > 0 { await Task.yield() }
    #expect(await ledger.estimatedBytes == 0)
}

@Test func readingPresentationKeepsSnapshotLeaseAlive() async throws {
    let ledger = RetainedByteLedger(maximumEstimatedBytes: 32)
    var lease: RetainedByteLease? = try await ledger.retain(bytes: 12, category: .snapshot)
    var presentation: CodePresentation? = {
        let content = SnapshotText(
            "retained", lineStarts: [0], containsCarriageReturn: false,
            validatedLineCount: 1, validatedUTF16Length: 8, retainedStorageLease: lease)
        let snapshot = TextSnapshot(url: URL(fileURLWithPath: "/tmp/retained"), version: 1, content: content)
        return CodePresentation(reading: snapshot)
    }()

    lease = nil
    for _ in 0..<100 where await ledger.reservationCount == 0 { await Task.yield() }
    #expect(await ledger.estimatedBytes == 12)
    #expect(presentation?.text == "retained")

    presentation = nil
    for _ in 0..<100 where await ledger.reservationCount > 0 { await Task.yield() }
    #expect(await ledger.estimatedBytes == 0)
}

@Test func conservativeIndexedStorageReservationShrinksToActualLineIndex() async throws {
    let data = Data("a\r\nb\rc\n\u{0085}d\u{2028}e\u{2029}".utf8)
    let maximum = TextLimits.maximumIndexedBytes(forUTF8ByteCount: data.count)
    let ledger = RetainedByteLedger(maximumEstimatedBytes: maximum)
    let lease = try await ledger.retain(bytes: maximum, category: .snapshot)
    let indexed = try TextLimits.decodeIndexed(data, retaining: lease)
    let actual = data.count + (indexed.lineStarts?.count ?? 0) * MemoryLayout<Int>.stride
    try await ledger.reconcile(lease, to: actual)

    #expect(maximum >= actual)
    #expect(await ledger.estimatedBytes == actual)
}
