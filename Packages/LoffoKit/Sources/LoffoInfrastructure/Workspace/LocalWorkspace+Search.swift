import Foundation
import LoffoDocument
import LoffoDomain
import LoffoProcessing

extension LocalWorkspace: WorkspaceTextSearching {
    public func releaseSearchCache(for root: URL) async {
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL.path
        searchTrigrams.releaseWorkspace(canonicalRootPath: canonical)
    }

    private static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico", "icns",
        "pdf", "mp4", "m4v", "mov", "mp3", "wav", "m4a", "aac", "ogg", "flac", "zip", "gz", "tar",
        "bz2", "xz", "7z", "dmg", "pkg", "woff", "woff2", "ttf", "otf", "eot", "o", "a", "dylib",
        "so", "dll", "exe", "class", "jar", "pyc", "sqlite", "db", "car",
    ]

    public func searchText(
        _ query: ProjectSearchQuery,
        in root: URL,
        paths suppliedPaths: [String],
        expectedRootIdentity: WorkspaceRootIdentity?
    ) async throws -> ProjectSearchResults {
        guard !query.text.isEmpty else { return .empty }
        let matcher = try CompiledLineMatcher(query: query)
        let canonicalRootURL: URL
        if let expectedRootIdentity {
            let verifiedRoot = try await documents.openRoot(at: root)
            guard verifiedRoot.identity == expectedRootIdentity else {
                throw WorkspaceFailure.workspaceRootChanged
            }
            canonicalRootURL = verifiedRoot.url
        } else {
            canonicalRootURL = root.resolvingSymlinksInPath()
        }
        let canonicalRootPath = canonicalRootURL.path
        let queryMask = TrigramBloom256.queryMask(for: query)

        let candidatePaths: [String]
        if suppliedPaths.isEmpty {
            let listing = try await files(in: root)
            candidatePaths = listing.files.map(\.path)
        } else {
            candidatePaths = suppliedPaths
        }
        try Task.checkCancellation()

        let pathPatterns = Self.parsePathFilters(query.pathFilter)
        var filteredPaths: [String] = []
        filteredPaths.reserveCapacity(candidatePaths.count)
        var skipped = 0
        for path in candidatePaths {
            if Self.isKnownBinary(path: path) {
                skipped += 1
                continue
            }
            if !pathPatterns.isEmpty, !Self.matchesPathFilters(path, filters: pathPatterns) {
                continue
            }
            filteredPaths.append(path)
        }

        guard !filteredPaths.isEmpty else {
            return ProjectSearchResults(
                files: [], totalMatches: 0, searchedFileCount: 0, skippedFileCount: skipped,
                isLimited: false)
        }

        let workerLimit = min(4, filteredPaths.count)
        let documents = self.documents
        let processingAdmission = self.processingAdmission
        let trigramCache = self.searchTrigrams

        enum FileOutcome: Sendable {
            case matched(index: Int, result: ProjectSearchFileResult)
            case clean
            case skipped
        }

        var collected: [(Int, ProjectSearchFileResult)] = []
        var totalMatches = 0
        var searchedFiles = 0
        var hitLimit = false

        try await withThrowingTaskGroup(of: FileOutcome.self) { group in
            var nextIndex = 0
            func submitNext() -> Bool {
                guard !hitLimit, nextIndex < filteredPaths.count else { return false }
                let fileIndex = nextIndex
                let path = filteredPaths[fileIndex]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    let statHint: ProjectSearchTrigramCache.FileStatKey?
                    switch trigramCache.probe(
                        canonicalRootPath: canonicalRootPath, relativePath: path, queryMask: queryMask)
                    {
                    case .knownBinary:
                        return .skipped
                    case .definitelyNoMatch:
                        return .clean
                    case .mustRead(let key):
                        statHint = key
                    }

                    let data: Data
                    do {
                        data = try await documents.readPreviewData(
                            in: root, path: path, limit: TextLimits.bytes,
                            expectedRootIdentity: expectedRootIdentity)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch WorkspaceFailure.workspaceRootChanged,
                        WorkspaceFailure.workspaceRootTemporarilyUnavailable
                    {
                        throw WorkspaceFailure.workspaceRootChanged
                    } catch {
                        return .skipped
                    }
                    try Task.checkCancellation()
                    let workingCost = max(65_536, data.count * 2)
                    let computed: (outcome: FileOutcome, isBinary: Bool, bloom: TrigramBloom256) =
                        try await processingAdmission.run(memory: .estimate(workingCost)) {
                            try Task.checkCancellation()
                            // Skip binary files containing NUL bytes in their leading 8 KiB.
                            if data.prefix(8_192).contains(0) {
                                return (.skipped, true, .empty)
                            }
                            guard let content = String(data: data, encoding: .utf8) else {
                                return (.skipped, true, .empty)
                            }
                            let bloom = statHint != nil ? TrigramBloom256.build(from: data) : .empty
                            let scanned = try Self.scanFile(path: path, content: content, matcher: matcher)
                            if scanned.matches.isEmpty {
                                return (.clean, false, bloom)
                            }
                            return (.matched(index: fileIndex, result: scanned), false, bloom)
                        }
                    if let statHint {
                        await trigramCache.record(
                            canonicalRootPath: canonicalRootPath, relativePath: path,
                            statKey: statHint, isBinary: computed.isBinary, bloom: computed.bloom)
                    }
                    return computed.outcome
                }
                return true
            }

            for _ in 0..<workerLimit { _ = submitNext() }

            while let outcome = try await group.next() {
                try Task.checkCancellation()
                switch outcome {
                case .clean:
                    searchedFiles += 1
                case .skipped:
                    skipped += 1
                case .matched(let idx, let fileResult):
                    searchedFiles += 1
                    let remaining = ProjectSearchResults.maximumTotalMatches - totalMatches
                    if remaining <= 0 {
                        hitLimit = true
                        group.cancelAll()
                        break
                    }
                    if fileResult.matches.count > remaining {
                        let clipped = ProjectSearchFileResult(
                            path: fileResult.path,
                            matches: Array(fileResult.matches.prefix(remaining)),
                            hasMoreInFile: true)
                        collected.append((idx, clipped))
                        totalMatches += clipped.matches.count
                        hitLimit = true
                        group.cancelAll()
                        break
                    } else {
                        collected.append((idx, fileResult))
                        totalMatches += fileResult.matches.count
                        if totalMatches >= ProjectSearchResults.maximumTotalMatches {
                            hitLimit = true
                            group.cancelAll()
                            break
                        }
                    }
                }
                if !hitLimit { _ = submitNext() }
            }
        }

        collected.sort { $0.0 < $1.0 }
        return ProjectSearchResults(
            files: collected.map(\.1),
            totalMatches: totalMatches,
            searchedFileCount: searchedFiles,
            skippedFileCount: skipped,
            isLimited: hitLimit || Self.nextIndexCheck(collected: collected))
    }

    private nonisolated static func nextIndexCheck(
        collected: [(Int, ProjectSearchFileResult)]
    ) -> Bool {
        collected.contains { $0.1.hasMoreInFile }
    }

    private nonisolated static func isKnownBinary(path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return !ext.isEmpty && binaryExtensions.contains(ext)
    }

    private nonisolated static func parsePathFilters(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private nonisolated static func matchesPathFilters(_ path: String, filters: [String]) -> Bool {
        let lower = path.lowercased()
        let base = (lower as NSString).lastPathComponent
        for filter in filters {
            if filter.hasPrefix("*.") {
                let suffix = String(filter.dropFirst())
                if base.hasSuffix(suffix) { return true }
            } else if lower.contains(filter) {
                return true
            }
        }
        return false
    }

    private struct CompiledLineMatcher: @unchecked Sendable {
        // NSRegularExpression is thread-safe for concurrent matching once initialized.
        let regex: NSRegularExpression?
        let needle: String
        let caseSensitive: Bool
        let wholeWord: Bool

        init(query: ProjectSearchQuery) throws {
            needle = query.text
            caseSensitive = query.isCaseSensitive
            wholeWord = query.isWholeWord
            if query.isRegex {
                let pattern = query.isWholeWord ? "\\b(?:\(query.text))\\b" : query.text
                let opts: NSRegularExpression.Options = query.isCaseSensitive ? [] : [.caseInsensitive]
                do {
                    regex = try NSRegularExpression(pattern: pattern, options: opts)
                } catch {
                    throw WorkspaceFailure.unavailable("Invalid regular expression.")
                }
            } else {
                regex = nil
            }
        }

        func firstMatches(in line: String, limit: Int) -> [NSRange] {
            let nsLine = line as NSString
            let length = nsLine.length
            guard length > 0, limit > 0 else { return [] }
            var found: [NSRange] = []
            if let regex {
                regex.enumerateMatches(
                    in: line, options: [], range: NSRange(location: 0, length: length)
                ) { match, _, stop in
                    guard let range = match?.range, range.length > 0 else { return }
                    found.append(range)
                    if found.count >= limit { stop.pointee = true }
                }
                return found
            }
            let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
            var searchRange = NSRange(location: 0, length: length)
            while searchRange.length > 0, found.count < limit {
                let range = nsLine.range(of: needle, options: options, range: searchRange)
                guard range.location != NSNotFound, range.length > 0 else { break }
                if !wholeWord || Self.isWholeWord(range: range, in: nsLine) {
                    found.append(range)
                }
                let next = NSMaxRange(range)
                guard next < length else { break }
                searchRange = NSRange(location: next, length: length - next)
            }
            return found
        }

        private static func isWholeWord(range: NSRange, in text: NSString) -> Bool {
            func isWordUnit(_ unit: unichar) -> Bool {
                unit == 95
                    || (unit >= 48 && unit <= 57)
                    || (unit >= 65 && unit <= 90)
                    || (unit >= 97 && unit <= 122)
                    || unit > 127
            }
            if range.location > 0, isWordUnit(text.character(at: range.location - 1)) {
                return false
            }
            let end = NSMaxRange(range)
            if end < text.length, isWordUnit(text.character(at: end)) {
                return false
            }
            return true
        }
    }

    private nonisolated static func scanFile(
        path: String, content: String, matcher: CompiledLineMatcher
    ) throws -> ProjectSearchFileResult {
        let needleLower =
            !matcher.caseSensitive && matcher.regex == nil ? matcher.needle.lowercased() : nil
        if matcher.regex == nil {
            if matcher.caseSensitive {
                guard content.contains(matcher.needle) else {
                    return ProjectSearchFileResult(path: path, matches: [])
                }
            } else if let needleLower {
                guard content.range(of: needleLower, options: .caseInsensitive) != nil else {
                    return ProjectSearchFileResult(path: path, matches: [])
                }
            }
        }

        var matches: [ProjectSearchMatch] = []
        var hasMore = false
        var lineNumber = 0
        var start = content.startIndex
        while start < content.endIndex {
            lineNumber += 1
            if lineNumber.isMultiple(of: 256) { try Task.checkCancellation() }
            var end = start
            while end < content.endIndex, !content[end].isNewline {
                end = content.index(after: end)
            }
            let lineText = String(content[start..<end])
            let remaining = ProjectSearchResults.maximumMatchesPerFile - matches.count + 1
            let ranges = matcher.firstMatches(in: lineText, limit: max(1, remaining))
            for range in ranges {
                if matches.count >= ProjectSearchResults.maximumMatchesPerFile {
                    hasMore = true
                    break
                }
                let (preview, adjustedRange) = makePreview(line: lineText, match: range)
                matches.append(
                    ProjectSearchMatch(
                        line: lineNumber,
                        column: range.location + 1,
                        preview: preview,
                        matchRange: adjustedRange))
            }
            if hasMore { break }
            if end < content.endIndex {
                start = content.index(after: end)
            } else {
                break
            }
        }
        return ProjectSearchFileResult(path: path, matches: matches, hasMoreInFile: hasMore)
    }

    private nonisolated static func makePreview(
        line: String, match: NSRange
    ) -> (preview: String, range: NSRange) {
        let nsLine = line as NSString
        let total = nsLine.length
        var lead = 0
        while lead < match.location {
            let c = nsLine.character(at: lead)
            if c == 32 || c == 9 { lead += 1 } else { break }
        }
        let maxWindow = 160
        var windowStart = lead
        if match.location - windowStart > 60 {
            windowStart = max(lead, match.location - 44)
        }
        // Avoid splitting a UTF-16 surrogate pair at window edges.
        if windowStart > 0, windowStart < total,
            (0xDC00...0xDFFF).contains(nsLine.character(at: windowStart))
        {
            windowStart -= 1
        }
        var windowEnd = min(total, max(NSMaxRange(match), windowStart + maxWindow))
        if windowEnd < total, (0xD800...0xDBFF).contains(nsLine.character(at: windowEnd - 1)) {
            windowEnd -= 1
        }
        let prefixEllipsis = windowStart > lead ? "…" : ""
        let suffixEllipsis = windowEnd < total ? "…" : ""
        let slice = nsLine.substring(
            with: NSRange(location: windowStart, length: max(0, windowEnd - windowStart)))
        let prefixLen = (prefixEllipsis as NSString).length
        let clampedMatchLen = min(match.length, max(0, windowEnd - match.location))
        return (
            prefixEllipsis + slice + suffixEllipsis,
            NSRange(
                location: prefixLen + max(0, match.location - windowStart),
                length: max(0, clampedMatchLen))
        )
    }
}
