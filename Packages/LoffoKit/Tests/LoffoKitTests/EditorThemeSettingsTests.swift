import Foundation
import LoffoDomain
import LoffoEditorUI
import LoffoInfrastructure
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
    #expect(settings.theme.hexColor(for: .keyword) == "#11aa22")
    let restored = EditorThemeSettings(workspace: workspace, admission: admission, defaults: defaults)
    for _ in 0..<200 where restored.theme == .standard { try await Task.sleep(for: .milliseconds(5)) }
    #expect(restored.theme == settings.theme)

    try Data(repeating: 32, count: EditorSyntaxTheme.maximumImportBytes + 1).write(to: url)
    await #expect(throws: WorkspaceFailure.self) { try await settings.importFile(url) }
    #expect(settings.theme == restored.theme)
    #expect(defaults.data(forKey: "Loffo.editorThemeJSON") == encoded)

    try encoded.write(to: url)
    try await admission.acquire(bytes: 1)
    let lateImport = Task { try await settings.importFile(url) }
    for _ in 0..<200 where await admission.queuedJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    let queued = await admission.queuedJobs
    settings.reset()
    await admission.release(bytes: 1)
    #expect(queued == 1)
    await #expect(throws: CancellationError.self) { try await lateImport.value }
    #expect(settings.theme == .standard)
    #expect(defaults.object(forKey: "Loffo.editorThemeJSON") == nil)

    defaults.set(json, forKey: "Loffo.editorThemeJSON")
    let legacy = EditorThemeSettings(workspace: workspace, admission: admission, defaults: defaults)
    for _ in 0..<200 where legacy.theme == .standard { try await Task.sleep(for: .milliseconds(5)) }
    #expect(legacy.theme == restored.theme)
}
