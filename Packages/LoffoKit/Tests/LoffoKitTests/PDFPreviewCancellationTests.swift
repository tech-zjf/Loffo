import Foundation
import LoffoDomain
import LoffoProcessing
import Testing

@testable import LoffoInfrastructure

@Test func cancellingAnActivePDFDecoderKeepsItsReservationUntilItExits() async throws {
    let folder = try TemporaryFolder()
    try Data("test input".utf8).write(to: folder.url.appendingPathComponent("preview.pdf"))
    let reservedBytes = PDFPreviewLimits.maximumWorkingBytes
    let admission = WorkAdmission(maximumJobs: 1, maximumBytes: reservedBytes)
    let workspace = LocalWorkspace(gitExecutable: nil, previewAdmission: admission)
    let (entered, signalEntered) = AsyncStream<Void>.makeStream()
    let releaseDecoder = DispatchSemaphore(value: 0)
    defer { releaseDecoder.signal() }
    let rendering = Task {
        defer { signalEntered.finish() }
        return try await workspace.pdfPreview(
            in: folder.url, path: "preview.pdf", expectedRootIdentity: nil,
            decode: { _ in
                signalEntered.yield()
                #expect(releaseDecoder.wait(timeout: .now() + .seconds(5)) == .success)
                #expect(Task.isCancelled)
                return PDFPreview(pages: [], pageCount: 0)
            })
    }

    var enteredDecoder = entered.makeAsyncIterator()
    try #require(await enteredDecoder.next() != nil)
    rendering.cancel()
    #expect(await admission.activeJobs == 1)
    #expect(await admission.admittedBytes == reservedBytes)

    releaseDecoder.signal()
    await #expect(throws: CancellationError.self) { try await rendering.value }
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
}
