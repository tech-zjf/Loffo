import AVFoundation
import Foundation
import LoffoDocument
import LoffoDomain
import UniformTypeIdentifiers

/// A process-local AVURLAsset backed by a verified read lease, never by the workspace path.
public struct VerifiedVideoAsset: Sendable {
    public let id: UUID
    public let asset: AVURLAsset
}

/// Services AVFoundation byte ranges from a fixed, symlink-resistant file descriptor.
/// Request state is confined to `delegateQueue`; file reads use shared bounded background I/O.
final class VerifiedVideoAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let supportedExtensions: Set<String> = ["mp4", "m4v", "mov"]

    let id = UUID()
    let asset: AVURLAsset

    private struct PendingRequest {
        let request: AVAssetResourceLoadingRequest
        let endOffset: UInt64
    }

    private let lease: VerifiedFileReadLease
    private let io: BoundedIO
    private let contentType: String
    private let delegateQueue = DispatchQueue(label: "app.loffo.video-resource-loader")
    private var pending = PendingVideoRequestRegistry<PendingRequest>(
        maximumCount: VideoPreviewLimits.maximumPendingRequestsPerSession)
    private var reads: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var isInvalidated = false

    init(lease: VerifiedFileReadLease, fileExtension: String, io: BoundedIO) throws {
        guard let type = UTType(filenameExtension: fileExtension) else {
            throw VideoPreviewFailure.unsupportedFormat
        }
        self.lease = lease
        self.io = io
        contentType = type.identifier

        var components = URLComponents()
        components.scheme = "loffo-media"
        components.host = id.uuidString.lowercased()
        components.path = "/preview.\(fileExtension)"
        guard let resourceURL = components.url else { throw VideoPreviewFailure.unsupportedFormat }
        asset = AVURLAsset(url: resourceURL)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: delegateQueue)
    }

    func invalidate() async {
        await withCheckedContinuation { continuation in
            delegateQueue.async { [self] in
                guard !isInvalidated else {
                    continuation.resume()
                    return
                }
                isInvalidated = true
                for task in reads.values { task.cancel() }
                reads.removeAll()
                let requests = pending.values.map(\.request)
                pending.removeAll()
                asset.resourceLoader.setDelegate(nil, queue: nil)
                lease.close()
                for request in requests {
                    request.finishLoading(with: VideoPreviewFailure.sessionClosed)
                }
                continuation.resume()
            }
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !isInvalidated else {
            request.finishLoading(with: VideoPreviewFailure.sessionClosed)
            return true
        }
        if let information = request.contentInformationRequest {
            information.contentType = contentType
            information.contentLength = Int64(lease.size)
            information.isByteRangeAccessSupported = true
        }
        guard let dataRequest = request.dataRequest else {
            request.finishLoading()
            return true
        }

        let rawOffset = dataRequest.currentOffset
        guard rawOffset >= 0 else {
            request.finishLoading(with: VideoPreviewFailure.invalidRange)
            return true
        }
        let offset = UInt64(rawOffset)
        guard offset <= lease.size else {
            request.finishLoading(with: VideoPreviewFailure.invalidRange)
            return true
        }

        let endOffset: UInt64
        if dataRequest.requestsAllDataToEndOfResource {
            endOffset = lease.size
        } else {
            guard dataRequest.requestedLength >= 0,
                let requestedOffset = UInt64(exactly: dataRequest.requestedOffset),
                let length = UInt64(exactly: dataRequest.requestedLength)
            else {
                request.finishLoading(with: VideoPreviewFailure.invalidRange)
                return true
            }
            let (requestedEnd, overflow) = requestedOffset.addingReportingOverflow(length)
            guard !overflow else {
                request.finishLoading(with: VideoPreviewFailure.invalidRange)
                return true
            }
            endOffset = min(requestedEnd, lease.size)
        }

        let key = ObjectIdentifier(request)
        guard pending.insert(PendingRequest(request: request, endOffset: endOffset), for: key) else {
            request.finishLoading(with: VideoPreviewFailure.tooManyPendingRequests)
            return true
        }
        if offset >= endOffset {
            finish(key)
        } else {
            readNextChunk(key)
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(request)
        reads.removeValue(forKey: key)?.cancel()
        pending.removeValue(for: key)
    }

    private func readNextChunk(_ key: ObjectIdentifier) {
        guard !isInvalidated, let state = pending[key], let request = state.request.dataRequest else {
            return
        }
        let currentOffset = request.currentOffset
        guard currentOffset >= 0, let offset = UInt64(exactly: currentOffset), offset <= state.endOffset
        else {
            finish(key, error: VideoPreviewFailure.invalidRange)
            return
        }
        let remaining = state.endOffset - offset
        guard remaining > 0 else {
            finish(key)
            return
        }
        let count = Int(min(remaining, UInt64(VerifiedFileReadLease.maximumReadSize)))
        let io = self.io
        let lease = self.lease
        reads[key] = Task { [weak self] in
            do {
                let data = try await io.run { try lease.read(offset: offset, length: count) }
                guard !Task.isCancelled else { return }
                self?.delegateQueue.async { [weak self] in self?.deliver(data, key: key) }
            } catch is CancellationError {
                return
            } catch {
                self?.delegateQueue.async { [weak self] in self?.finish(key, error: error) }
            }
        }
    }

    private func deliver(_ data: Data, key: ObjectIdentifier) {
        reads.removeValue(forKey: key)
        guard let state = pending[key], let request = state.request.dataRequest else { return }
        guard !data.isEmpty else {
            finish(key, error: VideoPreviewFailure.sourceChanged)
            return
        }
        request.respond(with: data)
        if request.currentOffset < 0 || UInt64(request.currentOffset) >= state.endOffset {
            finish(key)
        } else {
            readNextChunk(key)
        }
    }

    private func finish(_ key: ObjectIdentifier, error: (any Error)? = nil) {
        reads.removeValue(forKey: key)?.cancel()
        guard let state = pending.removeValue(for: key) else { return }
        if let error {
            state.request.finishLoading(with: error)
        } else {
            state.request.finishLoading()
        }
    }
}
