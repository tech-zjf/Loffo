import Darwin
import Foundation
import LoffoDocument
import LoffoDomain

extension LocalWorkspace {
    public func repositoryObservationRoots(in root: URL) async throws -> [URL] {
        // Opening a workspace is the recovery point after installing Git. Background scans
        // share the result and never repeat a failed capability probe on each file save.
        guard let git, try await git.isAvailable(recheckIfMissing: true) else { return [] }
        var roots: Set<URL> = []
        for (index, argument) in ["--absolute-git-dir", "--git-common-dir"].enumerated() {
            let result = try await git.run(["rev-parse", argument], at: root)
            if result.status != 0, index == 0 { return [] }
            guard result.status == 0, var path = String(data: result.data, encoding: .utf8),
                path.last == "\n"
            else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
            path.removeLast()
            guard !path.isEmpty else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            let metadataPath = path
            let resolved = try await io.run {
                let directory = URL(fileURLWithPath: root.path, isDirectory: true)
                return URL(fileURLWithPath: metadataPath, relativeTo: directory)
                    .standardizedFileURL.resolvingSymlinksInPath()
            }
            roots.insert(resolved)
        }
        return roots.sorted { $0.path < $1.path }
    }

    public func repositoryObservationFiles(in root: URL) async throws -> [URL] {
        try Task.checkCancellation()
        let path = root.standardizedFileURL.path
        let generation = scanGeneration(for: path)
        let key = ScanKey(root: path, generation: generation, kind: .observationFiles)
        let subscriber = UUID()
        let result: [URL] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<[URL], any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if observationScans[key] != nil {
                    observationScans[key]?.subscribers[subscriber] = continuation
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            let files = try await self.discoverObservationFiles(in: root)
                            self.finishObservationScan(key: key, id: id, result: .success(files))
                        } catch {
                            self.finishObservationScan(key: key, id: id, result: .failure(error))
                        }
                    }
                    observationScans[key] = ObservationScan(
                        id: id, task: task, subscribers: [subscriber: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancelObservationSubscriber(key: key, subscriber: subscriber) }
        }
        try Task.checkCancellation()
        return result
    }

    public func revalidateRepositoryObservationFiles(in root: URL) async throws -> [URL] {
        try Task.checkCancellation()
        let path = root.standardizedFileURL.path
        let generation = scanGeneration(for: path)
        let key = ScanKey(root: path, generation: generation, kind: .observationFiles)
        let subscriber = UUID()
        let result: [URL] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<[URL], any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let id = pendingRevalidations[key], revalidations[id] != nil {
                    revalidations[id]?.subscribers[subscriber] = continuation
                    revalidationOwners[subscriber] = id
                } else {
                    let id = UUID()
                    let task = Task {
                        do {
                            try await Task.sleep(nanoseconds: self.revalidationDelayNanoseconds)
                            self.startRevalidation(key: key, id: id)
                            let files = try await self.discoverObservationFiles(in: root)
                            self.finishRevalidation(id: id, result: .success(files))
                        } catch {
                            self.finishRevalidation(id: id, result: .failure(error))
                        }
                    }
                    pendingRevalidations[key] = id
                    revalidations[id] = RevalidationScan(
                        key: key, task: task, subscribers: [subscriber: continuation])
                    revalidationOwners[subscriber] = id
                }
            }
        } onCancel: {
            Task { await self.cancelRevalidationSubscriber(subscriber) }
        }
        try Task.checkCancellation()
        return result
    }

    private func startRevalidation(key: ScanKey, id: UUID) {
        if pendingRevalidations[key] == id { pendingRevalidations.removeValue(forKey: key) }
    }

    private func cancelRevalidationSubscriber(_ subscriber: UUID) {
        guard let id = revalidationOwners.removeValue(forKey: subscriber),
            let continuation = revalidations[id]?.subscribers.removeValue(forKey: subscriber)
        else { return }
        continuation.resume(throwing: CancellationError())
        if revalidations[id]?.subscribers.isEmpty == true, let scan = revalidations.removeValue(forKey: id) {
            if pendingRevalidations[scan.key] == id { pendingRevalidations.removeValue(forKey: scan.key) }
            scan.task.cancel()
        }
    }

    private func finishRevalidation(id: UUID, result: Result<[URL], any Error>) {
        guard let scan = revalidations.removeValue(forKey: id) else { return }
        if pendingRevalidations[scan.key] == id { pendingRevalidations.removeValue(forKey: scan.key) }
        for (subscriber, continuation) in scan.subscribers {
            revalidationOwners.removeValue(forKey: subscriber)
            continuation.resume(with: result)
        }
    }

    private func cancelObservationSubscriber(key: ScanKey, subscriber: UUID) {
        guard let continuation = observationScans[key]?.subscribers.removeValue(forKey: subscriber) else {
            return
        }
        continuation.resume(throwing: CancellationError())
        if observationScans[key]?.subscribers.isEmpty == true {
            observationScans.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func finishObservationScan(key: ScanKey, id: UUID, result: Result<[URL], any Error>) {
        guard observationScans[key]?.id == id, let scan = observationScans.removeValue(forKey: key) else {
            return
        }
        for subscriber in scan.subscribers.values { subscriber.resume(with: result) }
    }

    private func discoverObservationFiles(in root: URL) async throws -> [URL] {
        guard let git, try await git.isAvailable() else { return [] }
        let configured = try await git.run(
            ["config", "--null", "--path", "--get", "core.attributesFile"], at: root)
        guard configured.status == 0 || configured.status == 1 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        let top = try await git.run(["rev-parse", "--show-toplevel"], at: root)
        guard top.status == 0, var topPath = String(data: top.data, encoding: .utf8), topPath.last == "\n"
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        topPath.removeLast()
        let base = URL(fileURLWithPath: topPath, isDirectory: true)
        var files: Set<URL> = []
        // Only these ancestor files affect a nested project's paths. Watching the entire parent
        // worktree would fan out every sibling package save to all open project windows.
        var ancestor = root.standardizedFileURL
        let worktreePath = base.standardizedFileURL.path
        while ancestor.path != worktreePath,
            ancestor.path.hasPrefix(worktreePath == "/" ? "/" : worktreePath + "/")
        {
            ancestor.deleteLastPathComponent()
            files.insert(ancestor.appendingPathComponent(".gitattributes"))
            files.insert(ancestor.appendingPathComponent(".gitignore"))
        }
        if root.standardizedFileURL.path != worktreePath {
            files.insert(base.appendingPathComponent(".gitmodules"))
            files.insert(base.appendingPathComponent(".git"))
        }
        if configured.status == 0 {
            guard configured.data.last == 0,
                let path = String(data: configured.data.dropLast(), encoding: .utf8), !path.isEmpty
            else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
            files.insert(URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL)
        } else {
            let environment = environmentOverride ?? ProcessInfo.processInfo.environment
            if let xdg = environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
                let directory = URL(fileURLWithPath: xdg, relativeTo: base).standardizedFileURL
                files.insert(directory.appendingPathComponent("git/attributes"))
            } else if let home = environment["HOME"], !home.isEmpty {
                let directory = URL(fileURLWithPath: home, relativeTo: base).standardizedFileURL
                files.insert(directory.appendingPathComponent(".config/git/attributes"))
            }
        }
        let origins = try await git.run(
            ["config", "--null", "--show-origin", "--name-only", "--list"], at: root)
        guard origins.status == 0, origins.data.isEmpty || origins.data.last == 0 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        let fields = origins.data.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count % 2 == 1 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            guard let origin = String(data: fields[index], encoding: .utf8) else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            guard origin.hasPrefix("file:") else { continue }
            let source = URL(fileURLWithPath: String(origin.dropFirst(5)), relativeTo: base)
                .standardizedFileURL
            files.insert(source)
        }
        let includes = try await git.run(
            ["config", "--null", "--show-origin", "--get-regexp", "^include(if\\..*)?\\.path$"], at: root)
        guard includes.status == 0 || includes.status == 1,
            includes.data.isEmpty || includes.data.last == 0
        else { throw WorkspaceFailure.unavailable("Git metadata location is unavailable.") }
        let includeFields = includes.data.split(separator: 0, omittingEmptySubsequences: false)
        guard includeFields.count % 2 == 1 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        for index in stride(from: 0, to: includeFields.count - 1, by: 2) {
            guard let origin = String(data: includeFields[index], encoding: .utf8) else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            guard origin.hasPrefix("file:") else { continue }
            let source = URL(fileURLWithPath: String(origin.dropFirst(5)), relativeTo: base)
                .standardizedFileURL
            guard let entry = String(data: includeFields[index + 1], encoding: .utf8),
                let newline = entry.firstIndex(of: "\n")
            else { continue }
            let key = entry[..<newline].lowercased()
            guard key == "include.path" || (key.hasPrefix("includeif.") && key.hasSuffix(".path")) else {
                continue
            }
            let path = String(entry[entry.index(after: newline)...])
            let expanded = (path as NSString).expandingTildeInPath
            let included = URL(fileURLWithPath: expanded, relativeTo: source.deletingLastPathComponent())
                .standardizedFileURL
            files.insert(included)
        }
        let configuredFiles = files
        return try await io.run {
            var candidates: Set<URL> = []
            for file in configuredFiles { candidates.formUnion(try Self.observationCandidates(file)) }
            return try Array(Set(candidates.map { try Self.existingParentObservationTarget($0) }))
                .sorted { $0.path < $1.path }
        }
    }

    /// Preserve every link and its eventual target, including targets that do not yet exist.
    private static func observationCandidates(_ file: URL) throws -> Set<URL> {
        var current = file.standardizedFileURL
        var result: Set<URL> = [current]
        var visited: Set<String> = []
        for _ in 0..<40 {
            guard visited.insert(current.path).inserted else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            let components = Array(current.pathComponents.dropFirst())
            var prefix = URL(fileURLWithPath: "/", isDirectory: true)
            var followed = false
            for (index, component) in components.enumerated() {
                prefix.appendPathComponent(component)
                var info = stat()
                if lstat(prefix.path, &info) != 0 {
                    guard errno == ENOENT else {
                        throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
                    }
                    return result
                }
                guard info.st_mode & S_IFMT == S_IFLNK else { continue }
                result.insert(prefix)
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: prefix.path)
                var resolved = URL(
                    fileURLWithPath: destination, relativeTo: prefix.deletingLastPathComponent()
                )
                .absoluteURL
                for remaining in components.dropFirst(index + 1) { resolved.appendPathComponent(remaining) }
                // Foundation maps /private/var back to /var when standardizing that directory.
                // Normalize components lexically so the same system link is not followed forever.
                var normalized: [String] = []
                for part in resolved.path.unicodeScalars.split(separator: "/").map(String.init) {
                    if part == "." { continue }
                    if part == ".." {
                        if !normalized.isEmpty { normalized.removeLast() }
                    } else {
                        normalized.append(part)
                    }
                }
                current = URL(fileURLWithPath: "/" + normalized.joined(separator: "/"))
                result.insert(current)
                followed = true
                break
            }
            if !followed { return result }
        }
        throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
    }

    /// Watch the first missing component so later directory creation advances the subscription.
    private static func existingParentObservationTarget(_ file: URL) throws -> URL {
        var target = file
        while true {
            let parent = target.deletingLastPathComponent()
            var info = stat()
            if stat(parent.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else {
                    throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
                }
                return target
            }
            guard errno == ENOENT, parent.path != target.path else {
                throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
            }
            target = parent
        }
    }

}
