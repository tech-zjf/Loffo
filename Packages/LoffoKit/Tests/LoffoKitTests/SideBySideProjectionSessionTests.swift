import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoFeatures

@Test @MainActor func sideBySideProjectionSessionCancelsQueuedWorkWithoutPublishing() async throws {
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: 32 * 1_024 * 1_024)
    let permit = try await admission.acquire(bytes: 32 * 1_024 * 1_024)
    let session = SideBySideProjectionSession(work: ProjectionWork(admission: admission))
    var completions = 0
    let syntax = ComparisonSyntax(
        before: SyntaxHighlights(spans: [], isLimited: false),
        after: SyntaxHighlights(spans: [], isLimited: false), inputBytes: 0)

    session.prepare(result: DiffResult(lines: [], isCoarse: false), syntax: syntax) { _ in
        completions += 1
    }
    for _ in 0..<100 {
        if await admission.queuedJobs == 1 { break }
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await admission.queuedJobs == 1)

    session.cancel()
    #expect(!session.isRunning)
    for _ in 0..<100 {
        if await admission.queuedJobs == 0 { break }
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await admission.queuedJobs == 0)
    #expect(await admission.activeJobs == 1)
    #expect(completions == 0)

    await permit.release()
    #expect(await admission.activeJobs == 0)
}
