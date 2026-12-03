import Combine
import Foundation
import LoffoDomain
import LoffoEditorUI
import LoffoProcessing
import OSLog

/// The editor theme is an application preference shared by all open windows.
@MainActor public final class EditorThemeSettings: ObservableObject {
    @Published private(set) var theme = EditorSyntaxTheme.standard
    private static let key = "Loffo.editorThemeJSON"
    private let workspace: any WorkspaceUserSelectedDataReading
    private let admission: WorkAdmission
    private let defaults: UserDefaults
    private var intent = UUID()
    private var changedSinceLaunch = false

    public init(
        workspace: any WorkspaceUserSelectedDataReading, admission: WorkAdmission,
        defaults: UserDefaults = .standard
    ) {
        self.workspace = workspace
        self.admission = admission
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.key)
        let data: Data
        if let bytes = stored as? Data {
            data = bytes
        } else if let legacy = stored as? String, legacy.utf8.count <= EditorSyntaxTheme.maximumImportBytes {
            data = Data(legacy.utf8)
        } else {
            return
        }
        Task { [weak self, admission] in
            do {
                let theme = try await Self.parse(data, admission: admission)
                guard let self, !self.changedSinceLaunch else { return }
                self.theme = theme
            } catch {
                Logger(subsystem: "app.loffo", category: "Preferences").error(
                    "Could not restore editor theme.")
            }
        }
    }

    func importFile(_ url: URL) async throws {
        let request = UUID()
        intent = request
        do {
            let data = try await workspace.readUserSelectedData(
                at: url, maximumBytes: EditorSyntaxTheme.maximumImportBytes)
            guard intent == request else { throw CancellationError() }
            let parsed = try await Self.parse(data, admission: admission)
            try Task.checkCancellation()
            guard intent == request else { throw CancellationError() }
            defaults.set(data, forKey: Self.key)
            changedSinceLaunch = true
            theme = parsed
        } catch {
            guard intent == request else { throw CancellationError() }
            throw error
        }
    }

    func reset() {
        intent = UUID()
        changedSinceLaunch = true
        defaults.removeObject(forKey: Self.key)
        theme = .standard
    }

    private static func parse(_ data: Data, admission: WorkAdmission) async throws -> EditorSyntaxTheme {
        guard data.count <= EditorSyntaxTheme.maximumImportBytes else { throw ThemeImportError.invalidTheme }
        return try await admission.run(bytes: max(64 * 1_024, data.count * 8)) {
            try EditorSyntaxTheme(importing: data)
        }
    }
}
