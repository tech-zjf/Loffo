import Darwin
import Foundation
import LoffoDomain

/// Holds a directory open while Git uses its volume identity alias.
///
/// The descriptor keeps the directory's `/.vol/<device>/<inode>` alias tied to the opened object if
/// its user-facing path is moved or replaced. Callers must retain this value through the complete
/// Git transaction and compare the captured identity before opening it.
final class PinnedGitDirectory: Sendable {
    let aliasURL: URL
    let identity: WorkspaceRootIdentity
    private let descriptor: Int32

    init(at url: URL, expectedIdentity: WorkspaceRootIdentity) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }

        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFDIR else {
            _ = close(descriptor)
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }
        let identity = WorkspaceRootIdentity(device: UInt64(opened.st_dev), inode: UInt64(opened.st_ino))
        guard identity == expectedIdentity else {
            _ = close(descriptor)
            throw WorkspaceFailure.workspaceRootChanged
        }

        let aliasURL = URL(fileURLWithPath: "/.vol/\(identity.device)/\(identity.inode)", isDirectory: true)
        var aliased = stat()
        guard stat(aliasURL.path, &aliased) == 0,
            UInt64(aliased.st_dev) == identity.device,
            UInt64(aliased.st_ino) == identity.inode,
            aliased.st_mode & S_IFMT == S_IFDIR
        else {
            _ = close(descriptor)
            throw WorkspaceFailure.unavailable("Git metadata location is unavailable.")
        }

        self.aliasURL = aliasURL
        self.identity = identity
        self.descriptor = descriptor
    }

    deinit {
        _ = close(descriptor)
    }
}
