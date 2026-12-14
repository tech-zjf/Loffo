import Combine
import Foundation
import LoffoDomain

/// Owns one window's selected document, visible presentation and logical navigation state.
@MainActor final class WorkspaceDocumentSession {
    private var publicationGate = PublicationGate()
    private var refreshGeneration = UUID()
    @Published private(set) var selected: String?
    @Published private(set) var presentation: CodePresentation?
    @Published private(set) var isPresentationStale = false
    @Published private(set) var filePreview: FilePreviewState = .none
    @Published private(set) var navigation: CodeNavigation?
    @Published private(set) var hunkCursor = 0

    var publicationIntent: UUID { publicationGate.intent }
    var acceptedPublication: PresentationStamp? { publicationGate.accepted }
    var currentRefreshGeneration: UUID { refreshGeneration }

    @discardableResult func acceptPublication(_ stamp: PresentationStamp) -> Bool {
        publicationGate.accept(stamp)
    }

    func resetPublication() {
        publicationGate.reset()
    }

    @discardableResult func invalidateRefresh() -> UUID {
        refreshGeneration = UUID()
        return refreshGeneration
    }

    func beginSelection(_ path: String) {
        resetPublication()
        invalidateRefresh()
        selected = path
        isPresentationStale = false
        hunkCursor = 0
        navigation = nil
    }

    func setPresentation(_ value: CodePresentation?) {
        presentation = value
        guard let value, hunkCursor > 0, hunkCursor >= value.hunkStarts.count else { return }
        hunkCursor = max(0, value.hunkStarts.count - 1)
        navigation = nil
    }

    func setStale(_ value: Bool) {
        isPresentationStale = value
    }

    func setPreview(_ value: FilePreviewState) {
        filePreview = value
    }

    func setNavigation(_ value: CodeNavigation?) {
        navigation = value
    }

    func setHunkCursor(_ value: Int) {
        hunkCursor = value
    }

    func close() {
        resetPublication()
        invalidateRefresh()
        selected = nil
        setPresentation(nil)
        isPresentationStale = false
        filePreview = .none
        navigation = nil
        hunkCursor = 0
    }
}
