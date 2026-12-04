import Foundation
import LoffoDomain
import LoffoEditorUI
import LoffoInfrastructure
import LoffoProcessing
import Testing

@testable import LoffoFeatures

@Test @MainActor func themeImportsUseBoundedInputAndRestoreOriginalJSONEncoding() async throws {
    let suite = "app.loffo.tests.theme.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = LocalWorkspace(gitExecutable: nil)
    let admission = WorkAdmission(maximumJobs: 1)
    let settings = EditorThemeSettings(workspace: workspace, admission: admission, defaults: defaults)
    let folder = try TemporaryFolder()
    let url = folder.url.appendingPathComponent("theme.json")
    let json =
        ##"{"colors":{"editor.foreground":"#884422"},"tokenColors":[{"scope":"keyword","settings":{"foreground":"#11aa22"}}]}"##
    let encoded = try #require(json.data(using: .utf16))
    try encoded.write(to: url)
    try await settings.importFile(url)
    #expect(settings.theme.hexForeground == "#884422")
    #expect(settings.theme.hexColor(for: .keyword) == "#0C8019")
    let restored = EditorThemeSettings(workspace: workspace, admission: admission, defaults: defaults)
    for _ in 0..<200 where restored.theme == .standard { try await Task.sleep(for: .milliseconds(5)) }
    #expect(restored.theme == settings.theme)

    try Data(repeating: 32, count: EditorSyntaxTheme.maximumImportBytes + 1).write(to: url)
    await #expect(throws: WorkspaceFailure.self) { try await settings.importFile(url) }
    #expect(settings.theme == restored.theme)
    #expect(defaults.data(forKey: "Loffo.editorThemeJSON") == encoded)

    try encoded.write(to: url)
    let admissionPermit = try await admission.acquire(bytes: 1)
    let lateImport = Task { try await settings.importFile(url) }
    for _ in 0..<200 where await admission.queuedJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    let queued = await admission.queuedJobs
    settings.reset()
    await admissionPermit.release()
    #expect(queued == 1)
    await #expect(throws: CancellationError.self) { try await lateImport.value }
    #expect(settings.theme == .standard)
    #expect(defaults.object(forKey: "Loffo.editorThemeJSON") == nil)

    defaults.set(json, forKey: "Loffo.editorThemeJSON")
    let legacy = EditorThemeSettings(workspace: workspace, admission: admission, defaults: defaults)
    for _ in 0..<200 where legacy.theme == .standard { try await Task.sleep(for: .milliseconds(5)) }
    #expect(legacy.theme == restored.theme)
}

@Test func importedDarkAndDefaultInkRemainReadableOnDiffAndSelectionSurfaces() throws {
    func luminance(_ digits: String) throws -> Double {
        let rgb = try #require(
            UInt32(digits.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16))
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
    let json =
        ##"{"colors":{"editor.foreground":"#D4D4D4"},"tokenColors":[{"scope":"keyword","settings":{"foreground":"#FFFFFF"}}]}"##
    let imported = try EditorSyntaxTheme(importing: Data(json.utf8))
    for ink in [
        imported.hexForeground, imported.hexColor(for: .keyword),
        EditorSyntaxTheme.standard.hexColor(for: .number),
        EditorSyntaxTheme.standard.hexColor(for: .parameter),
    ] {
        for canvas in ["FFFFFF", "F1F9F1", "FDF0F2", "FDEFEB"] {
            let ratio = (try luminance(canvas) + 0.05) / (try luminance(ink) + 0.05)
            #expect(ratio >= 4.5)
        }
    }
}
