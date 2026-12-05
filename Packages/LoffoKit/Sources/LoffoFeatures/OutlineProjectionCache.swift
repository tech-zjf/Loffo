import Foundation
import LoffoDomain
import LoffoProcessing

/// Only an open outline subscribes. Highlight refinement can reuse the same immutable source outline.
public actor OutlineProjectionCache {
    private struct Key: Hashable, Sendable {
        let contentID: UUID
        let fileExtension: String
    }

    public typealias Extract = @Sendable (String, URL) throws -> DocumentOutline
    private let extract: Extract
    private let cache: SharedProjectionCache<Key, DocumentOutline>

    public init(admission: WorkAdmission, extract: @escaping Extract) {
        self.extract = extract
        cache = SharedProjectionCache(
            admission: admission, maximumEntries: 32, maximumBytes: 1_024 * 1_024,
            byteCost: { result in
                result.symbols.reduce(64) { $0 + $1.displayText.utf8.count + $1.name.utf8.count + 64 }
            })
    }

    nonisolated func outline(for presentation: CodePresentation, path: String) async throws -> DocumentOutline
    {
        let url = URL(fileURLWithPath: path)
        let key = Key(
            contentID: presentation.readingContentID ?? presentation.id,
            fileExtension: url.pathExtension.lowercased())
        let estimate = max(64 * 1_024, presentation.text.utf8.count * 12)
        return try await cache.value(for: key, memory: .bytes(estimate)) { [extract] in
            try extract(presentation.text, url)
        }
    }

    public nonisolated func discardAll() async { await cache.discardAll() }
    public var cachedEstimatedBytes: Int { get async { await cache.cachedBytes } }
    public var cachedEntryCount: Int { get async { await cache.entryCount } }
    var diagnosticEntryCount: Int { get async { await cache.entryCount } }
    var diagnosticBuildCount: Int { get async { await cache.buildCount } }
    var diagnosticSubscriberCount: Int { get async { await cache.subscriberCount } }
}
