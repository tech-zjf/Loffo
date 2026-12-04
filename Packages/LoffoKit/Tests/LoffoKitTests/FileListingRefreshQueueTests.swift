import Foundation
import LoffoDomain
import Testing

@testable import LoffoFeatures

@Test func listingRefreshQueueCoalescesDebouncedRequestsWithoutMovingDeadline() {
    var queue = FileListingRefreshQueue()
    let start = ContinuousClock.now

    queue.enqueue(immediate: false, initialListing: nil, full: false, activeFullListing: false, now: start)
    queue.enqueue(
        immediate: false, initialListing: nil, full: false, activeFullListing: false,
        now: start + .milliseconds(50))

    let pending = queue.pending
    #expect(pending?.readyAt == start + .milliseconds(250))
    #expect(pending?.contentOnly == true)
    #expect(pending?.full == false)
    #expect(queue.take(whenVisible: true, now: start + .milliseconds(249)) == nil)
    #expect(queue.take(whenVisible: false, now: start + .milliseconds(250)) == nil)

    let ready = queue.take(whenVisible: true, now: start + .milliseconds(250))
    #expect(ready?.contentOnly == true)
    #expect(queue.pending == nil)
}

@Test func listingRefreshQueuePromotesUrgentWorkAndPreservesFullScanRequirement() {
    var queue = FileListingRefreshQueue()
    let start = ContinuousClock.now
    queue.enqueue(immediate: false, initialListing: nil, full: false, activeFullListing: false, now: start)
    queue.enqueue(
        immediate: true, initialListing: nil, full: false, activeFullListing: true,
        now: start + .milliseconds(25))

    let pending = queue.pending
    #expect(pending?.readyAt == start + .milliseconds(25))
    #expect(pending?.immediate == true)
    #expect(pending?.full == true)
    #expect(pending?.contentOnly == false)

    let ready = queue.take(whenVisible: false, now: start + .milliseconds(25))
    #expect(ready?.immediate == true)
    #expect(ready?.full == true)
}

@Test func listingRefreshQueueCarriesInitialListingAndClearDropsPendingWork() {
    var queue = FileListingRefreshQueue()
    let start = ContinuousClock.now
    let listing = FileListing(files: [], isLimited: false, usesGitIgnore: false)
    queue.enqueue(
        immediate: false, initialListing: listing, full: false,
        activeFullListing: false, now: start)

    #expect(queue.pending?.initialListing === listing)
    #expect(queue.pending?.full == true)
    queue.clear()
    #expect(queue.pending == nil)
}
