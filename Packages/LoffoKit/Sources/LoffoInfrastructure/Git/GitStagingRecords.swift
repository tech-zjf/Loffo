import Foundation
import LoffoDomain

/// Parses porcelain v2 -z. Split only the fixed ASCII fields; the rest of a record is a byte path.
enum GitStagingRecords {
    private static var invalid: WorkspaceFailure {
        .unavailable("Changed files could not be listed.")
    }

    static func decode(
        _ data: Data, objectIDLength: Int, isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> [StagingRecord] {
        guard objectIDLength == 40 || objectIDLength == 64 else { throw invalid }
        var remaining = data[...]
        func next() throws -> Data {
            guard let end = remaining.firstIndex(of: 0), end != remaining.startIndex else { throw invalid }
            let record = remaining[..<end]
            remaining = remaining[remaining.index(after: end)...]
            return record
        }

        var result: [StagingRecord] = []
        while !remaining.isEmpty {
            if isCancelled() { throw CancellationError() }
            let record = try next()
            guard record.dropFirst().first == 32 else { throw invalid }
            if record.first == UInt8(ascii: "#") { continue }  // Optional headers.
            guard result.count < 20_000 else { throw WorkspaceFailure.tooLarge }
            switch record.first {
            case UInt8(ascii: "?"):
                let path = record.dropFirst(2)
                guard !path.isEmpty else { throw invalid }
                result.append(.untracked(path: Data(path)))
            case UInt8(ascii: "1"), UInt8(ascii: "2"), UInt8(ascii: "u"):
                let renamed = record.first == UInt8(ascii: "2")
                let conflict = record.first == UInt8(ascii: "u")
                let last = conflict ? 10 : (renamed ? 9 : 8)
                let fields = record.split(separator: 32, maxSplits: last, omittingEmptySubsequences: false)
                guard fields.count == last + 1, fields.allSatisfy({ !$0.isEmpty }),
                    fields[1].count == 2, fields[2].count == 4
                else { throw invalid }
                let xy = String(decoding: fields[1], as: UTF8.self)
                let submodule = String(decoding: fields[2], as: UTF8.self)
                let path = Data(fields[last])
                if conflict {
                    guard ["DD", "AU", "UD", "UA", "DU", "AA", "UU"].contains(xy) else { throw invalid }
                    result.append(
                        .conflict(
                            path: path, kind: xy,
                            ancestor: try object(fields[3], fields[7], objectIDLength),
                            ours: try object(fields[4], fields[8], objectIDLength),
                            theirs: try object(fields[5], fields[9], objectIDLength),
                            worktreeMode: try mode(fields[6]), submodule: submodule))
                } else {
                    guard let staged = StagingRecord.Change(rawValue: String(xy.prefix(1))),
                        let unstaged = StagingRecord.Change(rawValue: String(xy.suffix(1))),
                        renamed
                            == ([staged, unstaged].contains(.renamed)
                                || [staged, unstaged].contains(.copied))
                    else { throw invalid }
                    result.append(
                        .tracked(
                            path: path, originalPath: renamed ? Data(try next()) : nil,
                            staged: staged, unstaged: unstaged,
                            head: try object(fields[3], fields[6], objectIDLength),
                            index: try object(fields[4], fields[7], objectIDLength),
                            worktreeMode: try mode(fields[5]), submodule: submodule))
                }
            default: throw invalid
            }
        }
        return result
    }

    private static func mode(_ field: Data) throws -> UInt32 {
        guard field.count == 6, field.allSatisfy({ (48...55).contains($0) }),
            let value = UInt32(String(decoding: field, as: UTF8.self), radix: 8)
        else { throw invalid }
        return value
    }

    private static func object(_ modeField: Data, _ id: Data, _ length: Int) throws -> StagingRecord.Object? {
        let mode = try mode(modeField)
        guard id.count == length, id.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw invalid
        }
        let absent = id.allSatisfy { $0 == 48 }
        guard (mode == 0) == absent else { throw invalid }
        return absent ? nil : StagingRecord.Object(mode: mode, id: String(decoding: id, as: UTF8.self))
    }
}
