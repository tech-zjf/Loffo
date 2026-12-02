import Foundation
import LoffoDomain

/// Git supplies children before parents. Unresolved parent lanes survive a page boundary.
struct CommitGraphLayout: Sendable {
    struct Row: Sendable {
        let lane: Int
        let entersFromAbove: Bool
        let through: IndexSet
        let parents: [Int]
    }

    private var pending: [String: Int] = [:]
    private var occupied = IndexSet()
    private(set) var rows: [String: Row] = [:]
    private(set) var width = 1

    mutating func append(_ commits: [FileCommit]) throws {
        for commit in commits {
            try Task.checkCancellation()
            let incoming = pending.removeValue(forKey: commit.id)
            let lane = incoming ?? nextFree
            occupied.remove(lane)
            let through = occupied
            var parents: [Int] = []
            for (index, id) in commit.parents.enumerated() {
                let target = pending[id] ?? (index == 0 ? lane : nextFree)
                pending[id] = target
                occupied.insert(target)
                parents.append(target)
                width = max(width, target + 1)
            }
            rows[commit.id] = Row(
                lane: lane, entersFromAbove: incoming != nil, through: through, parents: parents)
            width = max(width, lane + 1)
        }
    }

    private var nextFree: Int {
        guard let first = occupied.rangeView.first, first.lowerBound == 0 else { return 0 }
        return first.upperBound
    }
}
