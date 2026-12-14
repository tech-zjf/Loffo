import Darwin
import Foundation
import LoffoDomain

/// Worktree comparisons run with a private Git directory and a narrow allowlist of settings.
/// Reading the original config to discover driver names is not an execution boundary: a driver
/// could change before the worktree command reads that config, and attribute matching is separate
/// from the filesystem/stat operations that may trigger worktree conversion.
struct GitChangeContext: Sendable {
    static let paths = [
        "rev-parse", "--show-object-format=storage", "--path-format=absolute", "--show-toplevel",
        "--git-path", "index",
        "--git-path", "objects", "--git-path", "info/attributes", "--git-path", "info/sparse-checkout",
        "--git-path", "info/exclude", "--git-path", "shallow",
        "--shared-index-path",
    ]
    private static let settings: Set<String> = [
        "core.attributesfile", "core.autocrlf", "core.checkstat", "core.eol", "core.filemode",
        "core.excludesfile", "core.ignorecase", "core.precomposeunicode", "core.safecrlf",
        "core.sparsecheckout", "core.sparsecheckoutcone", "core.symlinks", "core.trustctime", "index.sparse",
    ]
    static let config = [
        "config", "--null", "--get-regexp",
        "^(" + settings.sorted().joined(separator: "|").replacingOccurrences(of: ".", with: "\\.") + ")$",
    ]
    let worktree: URL
    let arguments: [String]
    private let index: URL
    private let sharedIndex: URL?
    private let objects: String
    private let attributes: String
    private let sparsity: String
    private let excludes: String
    let shallowFile: URL
    let objectIDLength: Int
    private let capturedCommit: String?

    init(paths: CommandOutput, settings: CommandOutput, capturedCommit: String?) throws {
        guard paths.status == 0, settings.status == 0 || settings.status == 1,
            var locations = String(data: paths.data, encoding: .utf8), locations.last == "\n"
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        locations.removeLast()
        var entries = locations.split(separator: "\n", omittingEmptySubsequences: false)
        guard let format = entries.first, format == "sha1" || format == "sha256" else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        entries.removeFirst()
        guard (7...8).contains(entries.count), entries.allSatisfy({ $0.hasPrefix("/") }),
            entries[1].hasSuffix("/index"), entries[2].hasSuffix("/objects"),
            entries[3].hasSuffix("/info/attributes"), entries[4].hasSuffix("/info/sparse-checkout"),
            entries[5].hasSuffix("/info/exclude"), entries[6].hasSuffix("/shallow")
        else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        worktree = URL(fileURLWithPath: String(entries[0]), isDirectory: true)
        index = URL(fileURLWithPath: String(entries[1]), isDirectory: false)
        objects = String(entries[2])
        attributes = String(entries[3])
        sparsity = String(entries[4])
        excludes = String(entries[5])
        shallowFile = URL(fileURLWithPath: String(entries[6]), isDirectory: false)
        if entries.count == 8 {
            let shared = URL(fileURLWithPath: String(entries[7]), isDirectory: false)
            guard shared.lastPathComponent.hasPrefix("sharedindex.") else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            sharedIndex = shared
        } else {
            sharedIndex = nil
        }
        objectIDLength = format == "sha256" ? 64 : 40
        if let capturedCommit {
            guard capturedCommit.utf8.count == objectIDLength,
                capturedCommit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw WorkspaceFailure.unavailable("Git returned an invalid revision.") }
        }
        self.capturedCommit = capturedCommit

        var arguments: [String] = []
        for record in GitPathListing.nulSeparatedRecords(in: settings.data) {
            guard let entry = String(data: record, encoding: .utf8) else {
                throw WorkspaceFailure.unavailable("Changed files could not be listed.")
            }
            let key = entry.prefix(while: { $0 != "\n" })
            guard Self.settings.contains(String(key)) else {
                throw WorkspaceFailure.unavailable("Changed files could not be listed.")
            }
            arguments += [
                "-c", entry.count == key.count ? String(key) : key + "=" + entry.dropFirst(key.count + 1),
            ]
        }
        self.arguments = arguments
    }

    func withEnvironment<T>(_ body: ([String: String]) throws -> T) throws -> T {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("loffo-git-" + UUID().uuidString)
        try files.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        for name in ["refs", "objects", "info"] {
            try files.createDirectory(
                at: directory.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        // Keep the captured commit independent of later branch moves. Only an unborn repository
        // needs a symbolic HEAD pointing at a missing private ref.
        let head = capturedCommit ?? "ref: refs/heads/loffo-read-only"
        try Data((head + "\n").utf8).write(to: directory.appendingPathComponent("HEAD"))
        if objectIDLength == 64 {
            let config = "[core]\nrepositoryformatversion = 1\n[extensions]\nobjectformat = sha256\n"
            try Data(config.utf8).write(to: directory.appendingPathComponent("config"))
        }
        try files.createSymbolicLink(
            atPath: directory.appendingPathComponent("info/attributes").path, withDestinationPath: attributes)
        try files.createSymbolicLink(
            atPath: directory.appendingPathComponent("info/sparse-checkout").path,
            withDestinationPath: sparsity)
        try files.createSymbolicLink(
            atPath: directory.appendingPathComponent("info/exclude").path, withDestinationPath: excludes)
        // Blame must stop at the same boundary as the real worktree, even when the parent
        // objects are present after a previous fetch or are shared by another worktree.
        try files.createSymbolicLink(
            at: directory.appendingPathComponent("shallow"), withDestinationURL: shallowFile)
        // The porcelain diff drops stat-only matches using Git's built-in conversions. Its
        // optional index refresh must use our own files even when a specific Git build attempts
        // an index lock before testing --no-optional-locks.
        try Self.copyIndex(index, to: directory, allowsMissing: true)
        if let sharedIndex { try Self.copyIndex(sharedIndex, to: directory, allowsMissing: false) }
        return try body([
            "GIT_DIR": directory.path,
            "GIT_OBJECT_DIRECTORY": objects,
            "GIT_WORK_TREE": worktree.path,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
        ])
    }

    private static func copyIndex(_ source: URL, to directory: URL, allowsMissing: Bool) throws {
        // APFS clonefile emits ItemCloned on the *source* index, feeding our own recursive watcher.
        // Read the captured descriptor into the private index. Git's atomic replacements leave this
        // descriptor stable, and the byte limit also applies if a nonstandard writer grows it in place.
        let fd = open(source.resolvingSymlinksInPath().path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if allowsMissing && errno == ENOENT { return }
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            throw WorkspaceFailure.unavailable("Changed files could not be listed.")
        }
        guard info.st_size <= 32 * 1_024 * 1_024 else { throw WorkspaceFailure.tooLarge }
        let target = directory.appendingPathComponent(source.lastPathComponent)
        let out = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw WorkspaceFailure.unavailable("Changed files could not be listed.") }
        let output = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        defer { try? output.close() }
        var remaining = Int(info.st_size)
        while remaining > 0 {
            guard let block = try input.read(upToCount: min(remaining, 64 * 1_024)), !block.isEmpty else {
                throw WorkspaceFailure.unavailable("Changed files could not be listed.")
            }
            try output.write(contentsOf: block)
            remaining -= block.count
        }
        var after = stat()
        guard fstat(fd, &after) == 0, info.st_size == after.st_size,
            info.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            info.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
            info.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
            info.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        else { throw WorkspaceFailure.unavailable("Changed files could not be listed.") }

        // A fresh timestamp would make racily clean index entries appear safely older than the index.
        let timestamps = [info.st_atimespec, info.st_mtimespec]
        let restored = timestamps.withUnsafeBufferPointer { futimens(out, $0.baseAddress) }
        guard restored == 0 else { throw WorkspaceFailure.unavailable("Changed files could not be listed.") }
    }
}
