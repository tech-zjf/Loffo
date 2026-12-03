import Foundation

public struct OutlineSymbol: Identifiable, Equatable, Sendable {
    public let id: Int
    public let line: Int
    public let name: String
    public let displayText: String

    public init(id: Int, line: Int, name: String, displayText: String) {
        self.id = id
        self.line = line
        self.name = name
        self.displayText = displayText
    }
}

public enum DocumentOutline: Equatable, Sendable {
    case unsupported
    case declarations([OutlineSymbol], isPartial: Bool)

    public var symbols: [OutlineSymbol] {
        if case .declarations(let symbols, _) = self { return symbols }
        return []
    }
}
