import AVFoundation
import AVKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import LoffoDiff
import LoffoDomain
import LoffoFeatures
import LoffoProcessing
import LoffoSyntax
import PDFKit
import Testing

@testable import LoffoEditorUI
@testable import LoffoInfrastructure

@Test func imagePreviewDecodesOnlyAStaticBoundedThumbnail() throws {
    let sourceData = try pngFixture(width: 3_200, height: 1_600)
    let preview = try ImagePreviewDecoder.decode(sourceData)

    #expect(preview.pixelWidth == 3_200)
    #expect(preview.pixelHeight == 1_600)
    #expect(preview.frameCount == 1)
    #expect(preview.thumbnailData.count <= ImagePreviewLimits.maximumThumbnailBytes)
    let thumbnail = CGImageSourceCreateWithData(preview.thumbnailData as CFData, nil)
    #expect(thumbnail != nil)
    if let thumbnail, let image = CGImageSourceCreateImageAtIndex(thumbnail, 0, nil) {
        #expect(image.width == ImagePreviewLimits.maximumThumbnailDimension)
        #expect(image.height <= ImagePreviewLimits.maximumThumbnailDimension)
    }
}

@Test func imagePreviewRejectsCorruptAndOversizedSourcesExplicitly() throws {
    do {
        _ = try ImagePreviewDecoder.decode(Data("not an image".utf8))
        Issue.record("Corrupt image data was accepted.")
    } catch let error as ImagePreviewFailure {
        #expect(error == .invalidImage || error == .unsupportedFormat)
    }

    do {
        _ = try ImagePreviewDecoder.decode(
            Data(repeating: 0, count: ImagePreviewLimits.maximumFileBytes + 1))
        Issue.record("Oversized image data was accepted.")
    } catch let error as ImagePreviewFailure {
        #expect(error == .fileTooLarge)
    }
}

@Test func workspaceImagePreviewUsesRootIdentityAndRefusesFileSymlinks() async throws {
    let folder = try TemporaryFolder()
    let workspace = LocalWorkspace(gitExecutable: nil)
    let source = try pngFixture(width: 8, height: 8)
    try source.write(to: folder.url.appendingPathComponent("source.png"))
    let identity = try await workspace.rootIdentity(at: folder.url)
    let preview = try await workspace.imagePreview(
        in: folder.url, path: "source.png", expectedRootIdentity: identity)
    #expect(preview.pixelWidth == 8)
    #expect(preview.pixelHeight == 8)

    try FileManager.default.createSymbolicLink(
        at: folder.url.appendingPathComponent("link.png"),
        withDestinationURL: folder.url.appendingPathComponent("source.png"))
    do {
        _ = try await workspace.imagePreview(
            in: folder.url, path: "link.png", expectedRootIdentity: identity)
        Issue.record("A symbolic link was followed while previewing an image.")
    } catch let error as WorkspaceFailure {
        guard case .unavailable = error else {
            Issue.record("Unexpected image symlink failure: \(error)")
            return
        }
    }
}

@Test func imagePreviewPipelinesUseSharedAdmissionAndReleaseAfterFailure() async throws {
    let folder = try TemporaryFolder()
    let firstImage = try pngFixture(width: 8, height: 8)
    try firstImage.write(to: folder.url.appendingPathComponent("first.png"))
    try firstImage.write(to: folder.url.appendingPathComponent("second.png"))
    try Data("invalid image".utf8).write(to: folder.url.appendingPathComponent("broken.png"))

    let admission = WorkAdmission(
        maximumJobs: 1, maximumBytes: ImagePreviewLimits.maximumFileBytes)
    let reservedBytes = ImagePreviewLimits.maximumFileBytes
    let admissionPermit = try await admission.acquire(bytes: reservedBytes)
    let workspace = LocalWorkspace(gitExecutable: nil, previewAdmission: admission)
    let rootIdentity = try await workspace.rootIdentity(at: folder.url)
    let first = Task {
        try await workspace.imagePreview(
            in: folder.url, path: "first.png", expectedRootIdentity: rootIdentity)
    }
    let second = Task {
        try await workspace.imagePreview(
            in: folder.url, path: "second.png", expectedRootIdentity: rootIdentity)
    }

    for _ in 0..<200 where await admission.queuedJobs < 2 {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await admission.activeJobs == 1)
    #expect(await admission.queuedJobs == 2)
    await admissionPermit.release()

    #expect(try await first.value.pixelWidth == 8)
    #expect(try await second.value.pixelWidth == 8)
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)

    do {
        _ = try await workspace.imagePreview(
            in: folder.url, path: "broken.png", expectedRootIdentity: rootIdentity)
        Issue.record("An invalid image unexpectedly produced a preview.")
    } catch let error as ImagePreviewFailure {
        #expect(error == .invalidImage || error == .unsupportedFormat)
    }
    #expect(await admission.activeJobs == 0)
    #expect(await admission.admittedBytes == 0)
}

@Test func previewMediaClassificationUsesExplicitLocalFormatLists() {
    #expect(PreviewMediaKind.classify(path: "Photo.JPEG") == .image)
    #expect(PreviewMediaKind.classify(path: "manual.PDF") == .pdf)
    #expect(PreviewMediaKind.classify(path: "clip.MOV") == .video)
    #expect(PreviewMediaKind.classify(path: "remote.mp4?token=x") == nil)
    #expect(PreviewMediaKind.classify(path: "archive.zip") == nil)
}

@Test func pdfPreviewRendersBoundedPagesAsStandaloneThumbnails() throws {
    let source = try pdfFixture(pageCount: 3)
    let preview = try PDFPreviewDecoder.decode(source)

    #expect(preview.pageCount == 3)
    #expect(preview.pages.count == 3)
    #expect(preview.pages.map(\.pageNumber) == [1, 2, 3])
    for page in preview.pages {
        #expect(page.pixelWidth <= PDFPreviewLimits.maximumPageDimension)
        #expect(page.pixelHeight <= PDFPreviewLimits.maximumPageDimension)
        #expect(page.thumbnailData.count > 0)
        #expect(page.thumbnailData.count <= PDFPreviewLimits.maximumTotalThumbnailBytes)
        #expect(CGImageSourceCreateWithData(page.thumbnailData as CFData, nil) != nil)
    }
}

@Test func pdfPreviewExplicitlyTruncatesLongDocumentsAndRejectsInvalidInputs() throws {
    let preview = try PDFPreviewDecoder.decode(pdfFixture(pageCount: 13))
    #expect(preview.pageCount == 13)
    #expect(preview.pages.count == PDFPreviewLimits.maximumRenderedPages)

    do {
        _ = try PDFPreviewDecoder.decode(Data("not a PDF".utf8))
        Issue.record("Invalid PDF data unexpectedly produced a preview.")
    } catch let error as PDFPreviewFailure {
        #expect(error == .invalidDocument)
    }

    do {
        _ = try PDFPreviewDecoder.decode(
            Data(repeating: 0, count: PDFPreviewLimits.maximumFileBytes + 1))
        Issue.record("Oversized PDF data unexpectedly produced a preview.")
    } catch let error as PDFPreviewFailure {
        #expect(error == .fileTooLarge)
    }
}

@Test func workspacePDFPreviewUsesRootIdentityAndRefusesFileSymlinks() async throws {
    let folder = try TemporaryFolder()
    let workspace = LocalWorkspace(gitExecutable: nil)
    try pdfFixture(pageCount: 2).write(to: folder.url.appendingPathComponent("manual.pdf"))
    let identity = try await workspace.rootIdentity(at: folder.url)
    let preview = try await workspace.pdfPreview(
        in: folder.url, path: "manual.pdf", expectedRootIdentity: identity)
    #expect(preview.pageCount == 2)
    #expect(preview.pages.count == 2)

    try FileManager.default.createSymbolicLink(
        at: folder.url.appendingPathComponent("linked.pdf"),
        withDestinationURL: folder.url.appendingPathComponent("manual.pdf"))
    do {
        _ = try await workspace.pdfPreview(
            in: folder.url, path: "linked.pdf", expectedRootIdentity: identity)
        Issue.record("A symbolic link was followed while previewing a PDF.")
    } catch let error as WorkspaceFailure {
        guard case .unavailable = error else {
            Issue.record("Unexpected PDF symlink failure: \(error)")
            return
        }
    }
}

@Test func videoPreviewDimensionBudgetAllows4KLandscapeAndPortrait() {
    #expect(VideoPreviewLimits.supportsFrame(width: 3_840, height: 2_160))
    #expect(VideoPreviewLimits.supportsFrame(width: 2_160, height: 3_840))
    #expect(!VideoPreviewLimits.supportsFrame(width: 7_680, height: 4_320))
    #expect(!VideoPreviewLimits.supportsFrame(width: .infinity, height: 1))
}

@Test func videoResourceRequestsHaveBoundedAdmissionAndExactRelease() {
    let limit = VideoPreviewLimits.maximumPendingRequestsPerSession
    var registry = PendingVideoRequestRegistry<Int>(maximumCount: limit)
    let requests = (0..<limit + 1).map { _ in NSObject() }
    let keys = requests.map(ObjectIdentifier.init)

    for index in 0..<limit {
        let inserted = registry.insert(index, for: keys[index])
        #expect(inserted)
    }
    #expect(registry.count == limit)
    let rejectedAtLimit = registry.insert(limit, for: keys[limit])
    let rejectedDuplicate = registry.insert(-1, for: keys[0])
    #expect(!rejectedAtLimit)
    #expect(!rejectedDuplicate)

    #expect(registry.removeValue(for: keys[0]) == 0)
    #expect(registry.removeValue(for: keys[0]) == nil)
    let insertedAfterRelease = registry.insert(limit, for: keys[limit])
    #expect(insertedAfterRelease)
    #expect(registry.count == limit)

    registry.removeAll()
    #expect(registry.count == 0)
    let insertedAfterReset = registry.insert(0, for: keys[0])
    #expect(insertedAfterReset)
}

@Test func videoAssetSessionUsesOpaqueResourceURLAndReleasesItsLoader() async throws {
    let folder = try TemporaryFolder()
    let workspace = LocalWorkspace(gitExecutable: nil)
    try Data("not a playable movie".utf8).write(to: folder.url.appendingPathComponent("clip.mov"))
    let identity = try await workspace.rootIdentity(at: folder.url)
    let session = try await workspace.openVideoAsset(
        in: folder.url, path: "clip.mov", expectedRootIdentity: identity)

    #expect(session.asset.url.scheme == "loffo-media")
    #expect(!session.asset.url.absoluteString.contains(folder.url.path))
    #expect(session.asset.resourceLoader.delegate != nil)

    await workspace.releaseVideoAsset(session.id)
    await workspace.releaseVideoAsset(session.id)
    #expect(session.asset.resourceLoader.delegate == nil)
}

@Test func verifiedVideoLoaderServesAssetMetadataFromTheReadLease() async throws {
    let folder = try TemporaryFolder()
    let fixture = try #require(Bundle.module.url(forResource: "preview-fixture", withExtension: "mp4"))
    try FileManager.default.copyItem(
        at: fixture, to: folder.url.appendingPathComponent("clip.mp4"))
    let workspace = LocalWorkspace(gitExecutable: nil)
    let identity = try await workspace.rootIdentity(at: folder.url)
    let session = try await workspace.openVideoAsset(
        in: folder.url, path: "clip.mp4", expectedRootIdentity: identity)
    defer { Task { await workspace.releaseVideoAsset(session.id) } }

    #expect(try await session.asset.load(.isPlayable))
    let tracks = try await session.asset.load(.tracks)
    #expect(tracks.contains { $0.mediaType == .video })
}

@Test @MainActor func videoPlaybackTracksUserIntentAndCompletion() async throws {
    let folder = try TemporaryFolder()
    let fixture = try #require(Bundle.module.url(forResource: "preview-fixture", withExtension: "mp4"))
    try FileManager.default.copyItem(
        at: fixture, to: folder.url.appendingPathComponent("clip.mp4"))
    let workspace = LocalWorkspace(gitExecutable: nil)
    let identity = try await workspace.rootIdentity(at: folder.url)
    let session = try await workspace.openVideoAsset(
        in: folder.url, path: "clip.mp4", expectedRootIdentity: identity)
    let player = AVPlayer(playerItem: AVPlayerItem(asset: session.asset))
    let playback = VideoPreviewPlayback(player: player) {
        Task { await workspace.releaseVideoAsset(session.id) }
    }
    defer { playback.close() }

    #expect(!playback.isPlaybackRequested)
    playback.togglePlayback()
    #expect(playback.isPlaybackRequested)
    for _ in 0..<300 {
        if !playback.isPlaybackRequested { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!playback.isPlaybackRequested)
}

@Test @MainActor func videoPlaybackPublishesStateChangesToItsObservedSurface() {
    let playback = VideoPreviewPlayback(player: AVPlayer()) {}
    var changeCount = 0
    let observation = playback.objectWillChange.sink { changeCount += 1 }

    playback.togglePlayback()

    #expect(playback.isPlaybackRequested)
    #expect(changeCount > 0)
    withExtendedLifetime(observation) {}
    playback.close()
}

@Test @MainActor func failedVideoDecodeIsShownAsAnExplicitPreviewError() async throws {
    let folder = try TemporaryFolder()
    try Data("not a valid movie".utf8).write(to: folder.url.appendingPathComponent("clip.mp4"))
    let workspace = LocalWorkspace(gitExecutable: nil)
    let identity = try await workspace.rootIdentity(at: folder.url)
    let session = try await workspace.openVideoAsset(
        in: folder.url, path: "clip.mp4", expectedRootIdentity: identity)
    let item = AVPlayerItem(asset: session.asset)
    let player = AVPlayer(playerItem: item)
    var releaseCount = 0
    let playback = VideoPreviewPlayback(player: player) {
        releaseCount += 1
        Task { await workspace.releaseVideoAsset(session.id) }
    }

    playback.togglePlayback()
    for _ in 0..<300 {
        if playback.failureMessage != nil { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(playback.failureMessage != nil)
    #expect(!playback.isPlaybackRequested)
    #expect(releaseCount == 1)
    #expect(player.currentItem == nil)

    playback.close()
    #expect(releaseCount == 1)
}

@Test func videoAssetSessionsHaveAnApplicationWideAdmissionLimit() async throws {
    let folder = try TemporaryFolder()
    let workspace = LocalWorkspace(gitExecutable: nil)
    try Data("movie".utf8).write(to: folder.url.appendingPathComponent("clip.mp4"))
    let identity = try await workspace.rootIdentity(at: folder.url)
    var sessions: [VerifiedVideoAsset] = []
    for _ in 0..<VideoPreviewLimits.maximumActiveSessions {
        sessions.append(
            try await workspace.openVideoAsset(
                in: folder.url, path: "clip.mp4", expectedRootIdentity: identity))
    }
    do {
        _ = try await workspace.openVideoAsset(
            in: folder.url, path: "clip.mp4", expectedRootIdentity: identity)
        Issue.record("The video session budget allowed one session too many.")
    } catch let error as VideoPreviewFailure {
        #expect(error == .tooManySessions)
    }
    for session in sessions { await workspace.releaseVideoAsset(session.id) }
}

@Test @MainActor func changingFilesClosesThePreviousWindowOwnedVideoPlayer() async throws {
    let folder = try TemporaryFolder()
    try Data("movie".utf8).write(to: folder.url.appendingPathComponent("clip.mp4"))
    try "text".write(to: folder.url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    let provider = StubVideoPreviewProvider()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub(), videoPreviewProvider: provider)
    defer { model.close() }

    await model.open(folder.url)
    model.select("clip.mp4")
    for _ in 0..<200 {
        if case .video = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard case .video = model.filePreview else {
        Issue.record("Selecting a supported video did not create a player session.")
        return
    }
    #expect(provider.openCount == 1)

    model.select("notes.txt")
    #expect(provider.closeCount == 1)
    model.close()
    #expect(provider.closeCount == 1)
}

@Test @MainActor func replacingSelectedVideoClosesAndReopensItsPreviewSession() async throws {
    let folder = try TemporaryFolder()
    let videoURL = folder.url.appendingPathComponent("clip.mp4")
    try Data("first video revision".utf8).write(to: videoURL)
    let provider = StubVideoPreviewProvider()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub(), videoPreviewProvider: provider)
    defer { model.close() }

    await model.open(folder.url)
    model.select("clip.mp4")
    for _ in 0..<200 {
        if case .video = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard case .video = model.filePreview else {
        Issue.record("The initial selected video did not open.")
        return
    }
    #expect(provider.openCount == 1)

    try Data("second video revision".utf8).write(to: videoURL, options: .atomic)
    for _ in 0..<400 {
        if provider.openCount == 2, case .video = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }

    #expect(provider.openCount == 2)
    #expect(provider.closeCount == 1)
    guard case .video = model.filePreview else {
        Issue.record("The replacement video session was not published.")
        return
    }
}

@Test @MainActor func replacingWorkspaceAtTheSamePathClosesItsVideoAndClearsThePreview() async throws {
    let folder = try TemporaryFolder()
    let root = folder.url.appendingPathComponent("project", isDirectory: true)
    let files = FileManager.default
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    try Data("original".utf8).write(to: root.appendingPathComponent("clip.mp4"))
    let provider = StubVideoPreviewProvider()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub(), videoPreviewProvider: provider)
    defer { model.close() }
    await model.open(root)
    model.select("clip.mp4")
    for _ in 0..<300 where provider.openCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
    try #require(provider.openCount == 1)
    try files.moveItem(at: root, to: folder.url.appendingPathComponent("old-project"))
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    model.refreshFiles(immediate: true)
    for _ in 0..<300 where model.selected != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.selected == nil)
    #expect(provider.closeCount == provider.openCount)
    guard case .none = model.filePreview else {
        Issue.record("A retired workspace retained its video preview")
        return
    }
}

@Test @MainActor func hidingWindowClosesVideoAndLateOpenCannotRetainItsSession() async throws {
    let folder = try TemporaryFolder()
    try Data("movie".utf8).write(to: folder.url.appendingPathComponent("clip.mp4"))
    let provider = DelayedFirstVideoPreviewProvider()
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub(), videoPreviewProvider: provider)
    defer { model.close() }

    await model.open(folder.url)
    model.select("clip.mp4")
    for _ in 0..<200 {
        if provider.openCount == 1 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(provider.openCount == 1)

    model.setVisible(false)
    provider.completeFirstOpen()
    for _ in 0..<200 {
        if provider.closeCount == 1 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(provider.closeCount == 1)
    if case .video = model.filePreview {
        Issue.record("A video session completed and remained attached to a hidden window.")
    }

    model.setVisible(true)
    for _ in 0..<200 {
        if provider.openCount == 2, case .video = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(provider.openCount == 2)
    #expect(provider.activeCount == 1)
    guard case .video(let playback) = model.filePreview else {
        Issue.record("Returning to a visible window did not reopen the selected video.")
        return
    }
    #expect(!playback.isPlaybackRequested)
}

@Test @MainActor func selectingImageLoadsPreviewWithoutCreatingATextPresentation() async throws {
    let folder = try TemporaryFolder()
    try pngFixture(width: 64, height: 32).write(to: folder.url.appendingPathComponent("cover.png"))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }

    await model.open(folder.url)
    #expect(model.files.contains { $0.path == "cover.png" })
    model.select("cover.png")
    for _ in 0..<200 {
        if case .image = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }

    if case .image(let preview) = model.filePreview {
        #expect(preview.pixelWidth == 64)
        #expect(preview.pixelHeight == 32)
    } else {
        Issue.record("Selecting the image did not publish a preview state.")
    }
    #expect(model.presentation == nil)

    model.setVisible(false)
    if case .image = model.filePreview {
        Issue.record("An occluded window retained its decoded image preview.")
    }

    model.setVisible(true)
    for _ in 0..<200 {
        if case .image = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    if case .image = model.filePreview {
        #expect(model.presentation == nil)
    } else {
        Issue.record("Returning to a visible window did not restore the image preview.")
    }
}

@Test @MainActor func selectingPDFLoadsBoundedPagePreviewsAndReleasesThemWhenHidden() async throws {
    let folder = try TemporaryFolder()
    try pdfFixture(pageCount: 2).write(to: folder.url.appendingPathComponent("manual.pdf"))
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }

    await model.open(folder.url)
    #expect(model.files.contains { $0.path == "manual.pdf" })
    model.select("manual.pdf")
    for _ in 0..<200 {
        if case .pdf = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard case .pdf(let preview) = model.filePreview else {
        Issue.record("Selecting the PDF did not publish a preview state.")
        return
    }
    #expect(preview.pageCount == 2)
    #expect(model.presentation == nil)

    model.setVisible(false)
    if case .pdf = model.filePreview {
        Issue.record("An occluded window retained its decoded PDF thumbnails.")
    }
    model.setVisible(true)
    for _ in 0..<200 {
        if case .pdf = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    if case .pdf(let restored) = model.filePreview {
        #expect(restored.pageCount == 2)
    } else {
        Issue.record("Returning to a visible window did not restore the PDF preview.")
    }
}

@Test @MainActor func cachedImageIsRevalidatedAfterSelectingAnotherFile() async throws {
    let folder = try TemporaryFolder()
    try pngFixture(width: 8, height: 6).write(to: folder.url.appendingPathComponent("cover.png"))
    try "notes".write(to: folder.url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    let model = WorkspaceModel(
        workspace: LocalWorkspace(gitExecutable: nil), syntax: TreeSyntax(), diff: LineDiff(),
        observer: FileWatchHub())
    defer { model.close() }

    await model.open(folder.url)
    model.select("cover.png")
    for _ in 0..<200 {
        if case .image = model.filePreview { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard case .image(let original) = model.filePreview else {
        Issue.record("The initial image preview did not load.")
        return
    }
    #expect(original.pixelWidth == 8)

    model.select("notes.txt")
    for _ in 0..<200 {
        if model.presentation?.text == "notes" { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try pngFixture(width: 17, height: 11).write(to: folder.url.appendingPathComponent("cover.png"))

    model.select("cover.png")
    for _ in 0..<200 {
        if case .image(let refreshed) = model.filePreview, refreshed.pixelWidth == 17 { break }
        if case .unavailable = model.filePreview { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard case .image(let refreshed) = model.filePreview else {
        Issue.record("Re-selecting a changed image did not produce a current preview.")
        return
    }
    #expect(refreshed.pixelWidth == 17)
    #expect(refreshed.pixelHeight == 11)
}

@MainActor @Test func displaySharesOneRasterUntilTheLastSubscriberLeaves() async throws {
    let residentAdmission = WorkAdmission(maximumJobs: 16, maximumBytes: 16 * 1_024 * 1_024)
    let store = ThumbnailDisplayStore(
        admission: WorkAdmission(), residentAdmission: residentAdmission)
    let preview = try ImagePreviewDecoder.decode(pngFixture(width: 1_600, height: 800))
    let first = store.acquire(preview.thumbnail)
    let second = store.acquire(preview.thumbnail)
    #expect(first === second)
    store.release(first)
    await second.work?.value
    guard case .ready(let image) = second.state else {
        Issue.record("The remaining subscriber did not receive the decoded bitmap.")
        return
    }
    #expect((image.width, image.height) == (1_600, 800))
    #expect(store.entryCount == 1)
    #expect(store.decodedBytes == image.bytesPerRow * image.height)
    #expect(await residentAdmission.activeJobs == 1)
    print("Thumbnail fixture: encoded=\(preview.thumbnailData.count) decoded=\(store.decodedBytes)")
    store.release(second)
    #expect(store.decodedBytes == 0)
    #expect(store.entryCount == 0)
    for _ in 0..<100 where await residentAdmission.activeJobs != 0 {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await residentAdmission.activeJobs == 0)
}

@MainActor @Test func thumbnailDisplayQueuesBitmapsAtTheSharedResidentBudget() async throws {
    let residentAdmission = WorkAdmission(maximumJobs: 4, maximumBytes: 16 * 1_024 * 1_024)
    let firstWindowStore = ThumbnailDisplayStore(
        admission: WorkAdmission(), residentAdmission: residentAdmission)
    let secondWindowStore = ThumbnailDisplayStore(
        admission: WorkAdmission(), residentAdmission: residentAdmission)
    let firstPreview = try ImagePreviewDecoder.decode(pngFixture(width: 1_600, height: 800))
    let secondPreview = try ImagePreviewDecoder.decode(pngFixture(width: 1_600, height: 800))
    let thirdPreview = try ImagePreviewDecoder.decode(pngFixture(width: 1_600, height: 800))
    let first = firstWindowStore.acquire(firstPreview.thumbnail)
    await first.work?.value
    #expect(await residentAdmission.activeJobs == 1)

    let second = secondWindowStore.acquire(secondPreview.thumbnail)
    for _ in 0..<100 where await residentAdmission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await residentAdmission.queuedJobs == 1)
    #expect(await residentAdmission.admittedBytes <= 16 * 1_024 * 1_024)
    if case .ready = second.state { Issue.record("A second bitmap bypassed the resident budget.") }

    secondWindowStore.release(second)
    for _ in 0..<100 where await residentAdmission.queuedJobs != 0 {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await residentAdmission.queuedJobs == 0)

    let third = secondWindowStore.acquire(thirdPreview.thumbnail)
    for _ in 0..<100 where await residentAdmission.queuedJobs == 0 {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await residentAdmission.queuedJobs == 1)

    firstWindowStore.release(first)
    for _ in 0..<100 {
        if case .ready = third.state { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    await third.work?.value
    guard case .ready = third.state else {
        Issue.record("The queued bitmap did not resume after resident bytes were released.")
        return
    }
    #expect(await residentAdmission.admittedBytes <= 16 * 1_024 * 1_024)

    secondWindowStore.release(third)
    for _ in 0..<100 where await residentAdmission.activeJobs != 0 {
        try await Task.sleep(for: .milliseconds(1))
    }
    #expect(await residentAdmission.activeJobs == 0)
    #expect(await residentAdmission.admittedBytes == 0)
}

@MainActor @Test func thumbnailDisplayCancellationCannotReplaceANewerEntry() async throws {
    let admission = WorkAdmission(maximumJobs: 1)
    let store = ThumbnailDisplayStore(admission: admission)
    let thumbnail = PreviewThumbnail(data: try pngFixture(width: 8, height: 16))
    let admissionPermit = try await admission.acquire(bytes: 0)
    let old = store.acquire(thumbnail)
    let oldWork = old.work
    store.release(old)
    let latest = store.acquire(thumbnail)
    await admissionPermit.release()
    await oldWork?.value
    await latest.work?.value
    #expect(old !== latest)
    guard case .loading = old.state, case .ready = latest.state else {
        Issue.record("Abandoned thumbnail work published into the wrong presentation.")
        return
    }
    store.release(latest)
    #expect(await admission.activeJobs == 0)
    #expect(await admission.queuedJobs == 0)
}

@MainActor @Test func invalidAndOversizeThumbnailsHaveExplicitDisplayFailures() async throws {
    let store = ThumbnailDisplayStore(admission: WorkAdmission())
    for data in [Data(), try pngFixture(width: 1_601, height: 8)] {
        let entry = store.acquire(PreviewThumbnail(data: data))
        await entry.work?.value
        if case .failed(let message) = entry.state {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Unsupported display data should produce a visible failure.")
        }
        #expect(store.decodedBytes == 0)
        store.release(entry)
    }
}

@Test func rotatedPDFPagesUseTheirDisplayedCropBoxAspectRatio() throws {
    let source = try pdfFixture(pageCount: 4)
    let document = try #require(PDFDocument(data: source))
    let rotations = [0, 90, 180, 270]
    for (index, rotation) in rotations.enumerated() {
        let page = try #require(document.page(at: index))
        page.rotation = rotation
    }
    let data = try #require(document.dataRepresentation())
    let preview = try PDFPreviewDecoder.decode(data)
    let first = try #require(preview.pages.first)
    #expect(first.pixelWidth < first.pixelHeight)
    for (page, rotation) in zip(preview.pages, rotations) {
        let swapsAxes = rotation % 180 != 0
        #expect(page.pixelWidth == (swapsAxes ? first.pixelHeight : first.pixelWidth))
        #expect(page.pixelHeight == (swapsAxes ? first.pixelWidth : first.pixelHeight))
    }
}

private func pngFixture(width: Int, height: Int) throws -> Data {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let image = context.makeImage()
    else { throw ImagePreviewFailure.invalidImage }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
    else { throw ImagePreviewFailure.invalidImage }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw ImagePreviewFailure.invalidImage }
    return data as Data
}

private func pdfFixture(pageCount: Int) throws -> Data {
    let imageData = try pngFixture(width: 320, height: 480)
    guard let image = NSImage(data: imageData) else { throw PDFPreviewFailure.invalidDocument }
    let document = PDFDocument()
    for index in 0..<pageCount {
        guard let page = PDFPage(image: image) else { throw PDFPreviewFailure.invalidDocument }
        document.insert(page, at: index)
    }
    guard let data = document.dataRepresentation() else { throw PDFPreviewFailure.invalidDocument }
    return data
}

@MainActor private final class StubVideoPreviewProvider: VideoPreviewProviding {
    private(set) var openCount = 0
    private(set) var closeCount = 0

    func open(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VideoPreviewPlayback {
        openCount += 1
        return VideoPreviewPlayback(player: AVPlayer()) { [weak self] in self?.closeCount += 1 }
    }
}

@MainActor private final class DelayedFirstVideoPreviewProvider: VideoPreviewProviding {
    private(set) var openCount = 0
    private(set) var closeCount = 0
    private(set) var activeCount = 0
    private var firstOpen: CheckedContinuation<VideoPreviewPlayback, any Error>?

    func open(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> VideoPreviewPlayback {
        openCount += 1
        if openCount == 1 {
            return try await withCheckedThrowingContinuation { firstOpen = $0 }
        }
        return makePlayback()
    }

    func completeFirstOpen() {
        firstOpen?.resume(returning: makePlayback())
        firstOpen = nil
    }

    private func makePlayback() -> VideoPreviewPlayback {
        activeCount += 1
        return VideoPreviewPlayback(player: AVPlayer()) { [weak self] in
            guard let self else { return }
            closeCount += 1
            activeCount -= 1
        }
    }
}
