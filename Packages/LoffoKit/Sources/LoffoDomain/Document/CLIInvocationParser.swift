import Foundation

public struct WorkspaceLaunchTarget: Sendable, Equatable {
    public let projectURL: URL
    public let relativeFile: String?
    public let line: Int?
    public let openInDiff: Bool

    public init(
        projectURL: URL,
        relativeFile: String? = nil,
        line: Int? = nil,
        openInDiff: Bool = false
    ) {
        self.projectURL = projectURL
        self.relativeFile = relativeFile
        self.line = line
        self.openInDiff = openInDiff
    }
}

/// Resolves CLI arguments, `loffo://` deep links, and dropped file/folder URLs into a safe
/// workspace root, optional relative file path, and 1-based line number.
public enum CLIInvocationParser {
    public static func parseURL(_ url: URL) -> WorkspaceLaunchTarget? {
        if url.isFileURL {
            return resolveFilesystemTarget(rawTarget: url.path, cwd: "/", openInDiff: false)
        }
        guard url.scheme?.lowercased() == "loffo" else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }
        let diff = value("diff") == "1" || value("diff") == "true"
        if let rawTarget = value("target"), !rawTarget.isEmpty {
            let cwd = value("cwd") ?? FileManager.default.currentDirectoryPath
            return resolveFilesystemTarget(rawTarget: rawTarget, cwd: cwd, openInDiff: diff)
        }
        guard let project = value("project"), !project.isEmpty else { return nil }
        let line = value("line").flatMap(Int.init).flatMap { $0 >= 1 ? $0 : nil }
        let file = value("file").flatMap { $0.isEmpty ? nil : $0 }
        return WorkspaceLaunchTarget(
            projectURL: URL(fileURLWithPath: project).standardizedFileURL,
            relativeFile: file,
            line: line,
            openInDiff: diff)
    }

    public static func parseArguments(
        _ arguments: [String],
        currentDirectory: String = FileManager.default.currentDirectoryPath
    ) -> WorkspaceLaunchTarget? {
        // Never intercept internal benchmark/smoke runner flags when `--project` is explicitly given.
        let openInDiff = arguments.contains("--diff")
        if let projectIdx = arguments.firstIndex(of: "--project"),
            arguments.count > projectIdx + 1
        {
            let projectURL = URL(
                fileURLWithPath: arguments[projectIdx + 1], relativeTo: URL(fileURLWithPath: currentDirectory)
            )
            .standardizedFileURL
            let file = arguments.firstIndex(of: "--file").flatMap { idx in
                arguments.count > idx + 1 ? arguments[idx + 1] : nil
            }
            let line = arguments.firstIndex(of: "--line").flatMap { idx in
                arguments.count > idx + 1 ? Int(arguments[idx + 1]) : nil
            }
            return WorkspaceLaunchTarget(
                projectURL: projectURL,
                relativeFile: file,
                line: line.flatMap { $0 >= 1 ? $0 : nil },
                openInDiff: openInDiff)
        }

        // Parse positional user argument (e.g. `Loffo .` or `Loffo src/App.swift:142`)
        var skipNext = false
        for arg in arguments.dropFirst() {
            if skipNext {
                skipNext = false
                continue
            }
            if arg.hasPrefix("-psn_") { continue }
            if ["--smoke-screenshot", "--benchmark-report", "--line", "--file", "--project"].contains(arg) {
                skipNext = true
                continue
            }
            if arg.hasPrefix("-") { continue }
            return resolveFilesystemTarget(
                rawTarget: arg, cwd: currentDirectory, openInDiff: openInDiff)
        }
        return nil
    }

    public static func resolveFilesystemTarget(
        rawTarget: String,
        cwd: String = FileManager.default.currentDirectoryPath,
        openInDiff: Bool = false
    ) -> WorkspaceLaunchTarget? {
        let fm = FileManager.default
        let baseDir = URL(fileURLWithPath: cwd, isDirectory: true)
        let expanded = (rawTarget as NSString).expandingTildeInPath

        func makeAbsolute(_ path: String) -> URL {
            if path.hasPrefix("/") {
                return URL(fileURLWithPath: path).standardizedFileURL
            }
            return URL(fileURLWithPath: path, relativeTo: baseDir).standardizedFileURL
        }

        // 1. Check if the exact string exists on disk first (handles filenames containing colons).
        var isDir: ObjCBool = false
        let directURL = makeAbsolute(expanded)
        if fm.fileExists(atPath: directURL.path, isDirectory: &isDir) {
            if isDir.boolValue {
                return WorkspaceLaunchTarget(
                    projectURL: directURL, relativeFile: nil, line: nil, openInDiff: openInDiff)
            }
            return targetForExistingFile(directURL, line: nil, openInDiff: openInDiff)
        }

        // 2. Otherwise strip trailing `:line` or `:Lline` or `:line:col`.
        let (strippedPath, parsedLine) = splitPathAndLine(expanded)
        let candidateURL = makeAbsolute(strippedPath)
        if fm.fileExists(atPath: candidateURL.path, isDirectory: &isDir) {
            if isDir.boolValue {
                return WorkspaceLaunchTarget(
                    projectURL: candidateURL, relativeFile: nil, line: nil, openInDiff: openInDiff)
            }
            return targetForExistingFile(candidateURL, line: parsedLine, openInDiff: openInDiff)
        }
        return nil
    }

    public static func splitPathAndLine(_ raw: String) -> (path: String, line: Int?) {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return (raw, nil) }
        // Try `path:line:col` first
        if parts.count >= 3,
            let col = Int(parts[parts.count - 1]), col >= 1,
            let line = parseLineToken(parts[parts.count - 2])
        {
            let prefix = parts.dropLast(2).joined(separator: ":")
            if !prefix.isEmpty { return (prefix, line) }
        }
        if let line = parseLineToken(parts[parts.count - 1]) {
            let prefix = parts.dropLast(1).joined(separator: ":")
            if !prefix.isEmpty { return (prefix, line) }
        }
        return (raw, nil)
    }

    private static func parseLineToken(_ token: Substring) -> Int? {
        let stripped =
            (token.hasPrefix("L") || token.hasPrefix("l"))
            ? token.dropFirst() : token
        guard let value = Int(stripped), value >= 1 else { return nil }
        return value
    }

    private static func targetForExistingFile(
        _ fileURL: URL, line: Int?, openInDiff: Bool
    ) -> WorkspaceLaunchTarget {
        let canonicalFile = fileURL.resolvingSymlinksInPath().standardizedFileURL
        let parentDir = canonicalFile.deletingLastPathComponent()
        let repoRoot = findEnclosingGitRoot(startingAt: parentDir) ?? parentDir
        let rootPrefix = repoRoot.path.hasSuffix("/") ? repoRoot.path : repoRoot.path + "/"
        let relative: String
        if canonicalFile.path.hasPrefix(rootPrefix) {
            relative = String(canonicalFile.path.dropFirst(rootPrefix.count))
        } else {
            relative = canonicalFile.lastPathComponent
        }
        return WorkspaceLaunchTarget(
            projectURL: repoRoot,
            relativeFile: relative,
            line: line,
            openInDiff: openInDiff)
    }

    private static func findEnclosingGitRoot(startingAt directory: URL) -> URL? {
        let fm = FileManager.default
        var current = directory.standardizedFileURL
        for _ in 0..<64 {
            let gitEntry = current.appendingPathComponent(".git").path
            if fm.fileExists(atPath: gitEntry) {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }
}
