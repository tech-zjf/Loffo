// Compile with QuickOpenIndex.swift and the Release LoffoDomain module.
import CryptoKit
import Foundation
import LoffoDomain

@main enum QuickOpenBenchmark {
    static func main() throws {
        guard CommandLine.arguments.count >= 2 else { throw CocoaError(.fileReadInvalidFileName) }
        let paths = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let files = paths.split(separator: 0).map { ProjectFile(path: String(decoding: $0, as: UTF8.self)) }
        let supplied = Array(CommandLine.arguments.dropFirst(2))
        let queries = supplied.isEmpty ? ["f", "file", "g0f12", "9998", "rts", "no-match"] : supplied
        let start = DispatchTime.now().uptimeNanoseconds
        let index = QuickOpenIndex(files: files)
        let built = DispatchTime.now().uptimeNanoseconds
        var digest = SHA256()
        var timings: [String: [UInt64]] = [:]
        for _ in 0..<9 {
            for query in queries {
                let entered = DispatchTime.now().uptimeNanoseconds
                let result = index.search(query)
                timings[query, default: []].append(DispatchTime.now().uptimeNanoseconds - entered)
                digest.update(data: Data([result.hasMore ? 1 : 0]))
                for file in result.files {
                    digest.update(data: Data(file.path.utf8))
                    digest.update(data: Data([0]))
                }
            }
        }
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let payload: [String: Any] = [
            "buildNanoseconds": built - start, "searchNanoseconds": timings,
            "orderedResultsSHA256": hash, "fileCount": files.count,
        ]
        FileHandle.standardOutput.write(
            try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys))
    }
}
