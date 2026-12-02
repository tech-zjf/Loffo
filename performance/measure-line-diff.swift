import Foundation
import LoffoDiff

@main enum LineDiffBenchmark {
    static func main() async throws {
        let before = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let after = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
        var splitting = [UInt64]()
        var comparing = [UInt64]()
        let engine = LineDiff()
        var counts = [Int]()
        for trial in 0..<12 {
            let splitStart = DispatchTime.now().uptimeNanoseconds
            let split = LineDiff.lines(after)
            let splitDuration = DispatchTime.now().uptimeNanoseconds - splitStart
            precondition(split.joined().utf8.elementsEqual(after.utf8))
            let compareStart = DispatchTime.now().uptimeNanoseconds
            let result = try await engine.compare(before: before, after: after)
            let compareDuration = DispatchTime.now().uptimeNanoseconds - compareStart
            precondition(!result.isCoarse)
            precondition(
                result.lines.lazy.filter { $0.kind != .added }.map(\.text).joined().utf8.elementsEqual(
                    before.utf8))
            precondition(
                result.lines.lazy.filter { $0.kind != .removed }.map(\.text).joined().utf8.elementsEqual(
                    after.utf8))
            counts = [split.count, result.added, result.removed]
            if trial >= 2 {
                splitting.append(splitDuration)
                comparing.append(compareDuration)
            }
        }
        let payload: [String: Any] = [
            "splitNanoseconds": splitting, "comparisonNanoseconds": comparing,
            "linesAddedRemoved": counts, "beforeBytes": before.utf8.count, "afterBytes": after.utf8.count,
        ]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: payload))
    }
}
