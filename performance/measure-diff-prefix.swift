import Foundation
import LoffoDiff

/// A dense 600-by-600 comparison with identical byte counts and two positions for the changed byte.
@main enum DiffPrefixMeasurement {
    static func main() async throws {
        let diff = LineDiff()
        let prefix = String(repeating: "p", count: 1_000)
        func file(marker: String, late: Bool) -> String {
            let first = late ? "x" : marker
            let last = late ? marker : "x"
            return (0..<600).map { row in
                "write(\"\(row % 10)\(first)\(prefix)\(last)\(row)\");\n"
            }.joined()
        }
        var samples: [String: [UInt64]] = ["early": [], "late": []]
        for pair in 0..<8 {
            for late in (pair.isMultiple(of: 2) ? [false, true] : [true, false]) {
                let old = file(marker: "A", late: late)
                let new = file(marker: "B", late: late)
                precondition(old.utf8.count == new.utf8.count)
                let start = DispatchTime.now().uptimeNanoseconds
                let result = try await diff.compare(before: old, after: new)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                precondition(!result.isCoarse && result.added == 600 && result.removed == 600)
                precondition(
                    result.lines.filter { $0.kind != .added }.map(\.text).joined().utf8.elementsEqual(
                        old.utf8))
                precondition(
                    result.lines.filter { $0.kind != .removed }.map(\.text).joined().utf8.elementsEqual(
                        new.utf8))
                if pair >= 2 {
                    samples[late ? "late" : "early", default: []].append(elapsed)
                }
            }
        }
        let report: [String: Any] = [
            "bytesPerSide": file(marker: "A", late: true).utf8.count,
            "samplesNanoseconds": samples,
        ]
        FileHandle.standardOutput.write(
            try JSONSerialization.data(withJSONObject: report, options: .sortedKeys))
    }
}
