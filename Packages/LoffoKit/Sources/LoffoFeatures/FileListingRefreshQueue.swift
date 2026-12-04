import Foundation
import LoffoDomain

struct ListingRefreshRequest {
    let readyAt: ContinuousClock.Instant
    let immediate: Bool
    let full: Bool
    let contentOnly: Bool
    let initialListing: FileListing?
}

/// Coalesces invalidations for one workspace without owning its worker or publication lifecycle.
struct FileListingRefreshQueue {
    private(set) var pending: ListingRefreshRequest?

    mutating func enqueue(
        immediate: Bool, initialListing: FileListing?, full: Bool,
        activeFullListing: Bool, now: ContinuousClock.Instant = .now
    ) {
        let previous = pending
        let userRequested = immediate || previous?.immediate == true
        let contentOnly = !full && !immediate && initialListing == nil
        pending = ListingRefreshRequest(
            readyAt: userRequested ? now : (previous?.readyAt ?? now + .milliseconds(250)),
            immediate: userRequested,
            full: full || activeFullListing || previous?.full == true || initialListing != nil,
            contentOnly: contentOnly && previous?.contentOnly != false,
            initialListing: initialListing)
    }

    mutating func take(
        whenVisible visible: Bool, now: ContinuousClock.Instant = .now
    ) -> ListingRefreshRequest? {
        guard let pending, visible || pending.immediate, pending.readyAt <= now else { return nil }
        self.pending = nil
        return pending
    }

    mutating func clear() {
        pending = nil
    }
}
