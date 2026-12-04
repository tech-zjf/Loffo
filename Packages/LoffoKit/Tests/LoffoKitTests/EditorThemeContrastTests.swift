import Foundation
import LoffoEditorUI
import Testing

@Test func importedDarkThemeInkIsReadableOnTheLightCanvas() throws {
    let vscode =
        ##"{"colors":{"editor.foreground":"#D4D4D4"},"tokenColors":[{"scope":"comment","settings":{"foreground":"#D4D4D4"}}]}"##
    let vscodeTheme = try EditorSyntaxTheme(importing: Data(vscode.utf8))
    #expect(vscodeTheme.hexForeground == "#6E6E6E")
    #expect(vscodeTheme.hexColor(for: .comment) == "#6E6E6E")

    let zed =
        ##"{"themes":[{"name":"Dark","appearance":"dark","style":{"foreground":"#D4D4D4","syntax":{"comment":{"color":"#D4D4D4"}}}}]}"##
    let zedTheme = try EditorSyntaxTheme(importing: Data(zed.utf8))
    #expect(zedTheme.hexForeground == "#6E6E6E")
    #expect(zedTheme.hexColor(for: .comment) == "#6E6E6E")
}
