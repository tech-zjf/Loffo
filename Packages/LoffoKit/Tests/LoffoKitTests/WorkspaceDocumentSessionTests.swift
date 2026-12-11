import LoffoDomain
import Testing

@testable import LoffoFeatures

@Test @MainActor func workspaceDocumentSessionClampsNavigationWhenPresentationChanges() {
    let session = WorkspaceDocumentSession()
    session.beginSelection("Sources/App.swift")
    session.setHunkCursor(3)
    session.setNavigation(CodeNavigation(line: 99))
    session.setStale(true)

    session.setPresentation(CodePresentation(text: "updated", hunkStarts: [4, 8]))

    #expect(session.hunkCursor == 1)
    #expect(session.navigation == nil)
    #expect(session.isPresentationStale)
}

@Test @MainActor func workspaceDocumentSelectionOwnsPresentationPublicationIntent() {
    let session = WorkspaceDocumentSession()
    let originalIntent = session.publicationIntent
    let originalGeneration = session.currentRefreshGeneration
    let original = PresentationStamp(intent: originalIntent, contentVersion: 12)
    #expect(session.acceptPublication(original))

    session.beginSelection("Sources/Next.swift")

    #expect(session.publicationIntent != originalIntent)
    #expect(session.currentRefreshGeneration != originalGeneration)
    #expect(session.acceptedPublication == nil)
    #expect(!session.acceptPublication(original))

    let selectionGeneration = session.currentRefreshGeneration
    session.close()
    #expect(session.currentRefreshGeneration != selectionGeneration)
}

@Test @MainActor func workspaceDocumentSessionCloseClearsWindowOwnedDocumentState() {
    let session = WorkspaceDocumentSession()
    session.beginSelection("README.md")
    session.setPresentation(CodePresentation(text: "read me"))
    session.setStale(true)
    session.setPreview(.unavailable(.image, "unavailable"))
    session.setNavigation(CodeNavigation(line: 4))
    session.setHunkCursor(2)

    session.close()

    #expect(session.selected == nil)
    #expect(session.presentation == nil)
    #expect(!session.isPresentationStale)
    if case .none = session.filePreview {
    } else {
        Issue.record("Closing a document session must release its media preview")
    }
    #expect(session.navigation == nil)
    #expect(session.hunkCursor == 0)
}

@Test @MainActor func workspaceDocumentSessionOwnsLoadingAndUnavailablePreviewTransitions() {
    let session = WorkspaceDocumentSession()
    session.setPreview(.loading(.image))
    if case .loading(.image) = session.filePreview {
    } else {
        Issue.record("The document session must own the in-flight media preview state")
    }

    session.setPreview(.unavailable(.image, "decode failed"))
    if case .unavailable(.image, "decode failed") = session.filePreview {
    } else {
        Issue.record("The document session must own the media failure state")
    }
}
