import Foundation
import LoffoDomain

// The baseline performs the separate editor line scan used before DocumentStore retained validated offsets.
@main enum ReadingLinesBenchmark {
    static func main() throws {
        let input = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        var samples = [UInt64]()
        var checksum = 0
        var count = 0
        for trial in 0..<15 {
            let start = DispatchTime.now().uptimeNanoseconds
            #if BASELINE
                let text = try TextLimits.decode(input)
                var starts = [0]
                var offset = 0
                for (index, character) in text.enumerated() {
                    if index.isMultiple(of: 4_096) { try Task.checkCancellation() }
                    offset += character.utf16.count
                    if character.isNewline { starts.append(offset) }
                }
            #else
                let text = try TextLimits.decodeIndexed(input)
                guard let starts = text.lineStarts else { throw CocoaError(.coderValueNotFound) }
            #endif
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if trial >= 3 { samples.append(elapsed) }
            count = starts.count
            checksum = starts.reduce(0, +)
        }
        let payload: [String: Any] = [
            "nanoseconds": samples, "bytes": input.count,
            "lineStarts": count, "sumOfOffsets": checksum,
        ]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: payload))
    }
}
