import Foundation
import Testing

@testable import LoffoFeatures

@Test @MainActor func copyPathConfirmationExpiresAfterThreeSeconds() async throws {
    let feedback = CopyPathFeedback()
    var received: String?
    feedback.copy("目录/file.swift") {
        received = $0
        return true
    }
    #expect(received == "目录/file.swift")
    #expect(feedback.isCopied)
    try await Task.sleep(for: .milliseconds(2_500))
    #expect(feedback.isCopied)
    for _ in 0..<200 where feedback.isCopied { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!feedback.isCopied)
}

@Test @MainActor func copyPathFailureAndSelectionResetClearConfirmation() async throws {
    let feedback = CopyPathFeedback(duration: .seconds(2))
    feedback.copy("first") { _ in true }
    #expect(feedback.isCopied)
    feedback.copy("second") { _ in false }
    #expect(!feedback.isCopied)
    feedback.copy("third") { _ in true }
    try await Task.sleep(for: .seconds(1))
    feedback.copy("fourth") { _ in true }
    // Leave a wide scheduling margin after the old timer deadline. A heavily loaded test runner
    // must not turn a correct new confirmation into a false failure.
    try await Task.sleep(for: .milliseconds(1_200))
    #expect(feedback.isCopied, "An older timer must not clear a newer confirmation")
    feedback.reset()
    #expect(!feedback.isCopied)
    try await Task.sleep(for: .milliseconds(1_100))
    #expect(!feedback.isCopied)
}
