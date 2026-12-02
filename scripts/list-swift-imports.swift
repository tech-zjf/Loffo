// Read source syntax so imports in every conditional branch are checked.
import Foundation
import SwiftParser
import SwiftSyntax

struct SourceImport: Encodable {
    let file: String
    let line: Int
    let module: String
}

final class ImportVisitor: SyntaxVisitor {
    let file: String
    let locations: SourceLocationConverter
    var imports: [SourceImport] = []

    init(file: String, tree: SourceFileSyntax) {
        self.file = file
        locations = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ImportDeclSyntax) -> SyntaxVisitorContinueKind {
        if let name = node.path.first?.name {
            let module = name.text.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            let line = locations.location(for: node.positionAfterSkippingLeadingTrivia).line
            imports.append(SourceImport(file: file, line: line, module: module))
        }
        return .skipChildren
    }
}

var imports: [SourceImport] = []
for path in CommandLine.arguments.dropFirst() {
    let source = try String(contentsOfFile: path, encoding: .utf8)
    let tree = Parser.parse(source: source)
    guard !tree.hasError else {
        FileHandle.standardError.write(Data("\(path): Swift source could not be parsed.\n".utf8))
        exit(1)
    }
    let visitor = ImportVisitor(file: path, tree: tree)
    visitor.walk(tree)
    imports.append(contentsOf: visitor.imports)
}
FileHandle.standardOutput.write(try JSONEncoder().encode(imports))
