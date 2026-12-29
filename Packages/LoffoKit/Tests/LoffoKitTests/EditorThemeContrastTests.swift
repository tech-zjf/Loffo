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

@Test func importedDarkAndLightThemesRemainReadableOnDarkCanvas() throws {
    func luminance(_ digits: String) throws -> Double {
        let rgb = try #require(
            UInt32(digits.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16))
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
    let lightThemeJSON =
        ##"{"colors":{"editor.foreground":"#10111A"},"tokenColors":[{"scope":"keyword","settings":{"foreground":"#1A0526"}}]}"##
    let imported = try EditorSyntaxTheme(importing: Data(lightThemeJSON.utf8))
    for ink in [
        imported.hexDarkForeground,
        imported.hexDarkColor(for: .keyword),
        EditorSyntaxTheme.standard.hexDarkForeground,
        EditorSyntaxTheme.standard.hexDarkColor(for: .keyword),
        EditorSyntaxTheme.standard.hexDarkColor(for: .comment),
    ] {
        // Check against dark canvas (#15161A), dark added (#162B1E), dark removed (#31181C), dark selection (#2E221D)
        for canvas in ["15161A", "162B1E", "31181C", "2E221D"] {
            let ratio = (try luminance(ink) + 0.05) / (try luminance(canvas) + 0.05)
            #expect(ratio >= 4.5)
        }
    }
}
