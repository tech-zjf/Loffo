import Darwin
import Foundation
import LoffoDomain

private func closeDescriptor(_ descriptor: Int32) { Darwin.close(descriptor) }

/// A read-only descriptor lease for media consumers that need bounded random access.
/// The lock serializes reads and close; the captured descriptors and file identity are immutable.
public final class VerifiedFileReadLease: @unchecked Sendable {
    public static let maximumReadSize = 256 * 1_024

    private let lock = NSLock()
    private var rootDescriptor: Int32
    private var directoryDescriptor: Int32
    private var fileDescriptor: Int32
    private let root: URL
    private let expectedRootIdentity: WorkspaceRootIdentity
    private let rootDevice: dev_t
    private let rootInode: ino_t
    private let ancestorIdentities: [(name: String, device: dev_t, inode: ino_t)]
    private let fileName: String
    private let initialFileInfo: stat
    public let size: UInt64

    public static func open(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) throws -> VerifiedFileReadLease {
        try StableFileReader.openReadLease(
            in: root, path: path, expectedRootIdentity: expectedRootIdentity)
    }

    fileprivate init(
        rootDescriptor: Int32, directoryDescriptor: Int32, fileDescriptor: Int32,
        root: URL, expectedRootIdentity: WorkspaceRootIdentity,
        rootInfo: stat, ancestorIdentities: [(name: String, device: dev_t, inode: ino_t)],
        fileName: String, initialFileInfo: stat
    ) {
        self.rootDescriptor = rootDescriptor
        self.directoryDescriptor = directoryDescriptor
        self.fileDescriptor = fileDescriptor
        self.root = root
        self.expectedRootIdentity = expectedRootIdentity
        rootDevice = rootInfo.st_dev
        rootInode = rootInfo.st_ino
        self.ancestorIdentities = ancestorIdentities
        self.fileName = fileName
        self.initialFileInfo = initialFileInfo
        size = UInt64(initialFileInfo.st_size)
    }

    deinit {
        close()
    }

    /// Ends this lease immediately. Reads already in progress finish before descriptors close;
    /// later reads fail explicitly. Calling this more than once is safe.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if rootDescriptor >= 0 { Darwin.close(rootDescriptor) }
        if directoryDescriptor >= 0 { Darwin.close(directoryDescriptor) }
        if fileDescriptor >= 0 { Darwin.close(fileDescriptor) }
        rootDescriptor = -1
        directoryDescriptor = -1
        fileDescriptor = -1
    }

    /// Reads at most `maximumReadSize` bytes. A replaced, mutated, or symlinked source fails.
    public func read(offset: UInt64, length: Int) throws -> Data {
        guard length >= 0, length <= Self.maximumReadSize else {
            throw WorkspaceFailure.unavailable("The media reader requested an oversized byte range.")
        }
        guard offset <= size else {
            throw WorkspaceFailure.unavailable("The media reader requested bytes past the end of the file.")
        }
        let available = size - offset
        let count = min(length, Int(min(available, UInt64(Int.max))))

        lock.lock()
        defer { lock.unlock() }
        guard rootDescriptor >= 0, directoryDescriptor >= 0, fileDescriptor >= 0 else {
            throw WorkspaceFailure.unavailable("The media read lease has been closed.")
        }
        try validateSourceIdentity()
        guard count > 0 else { return Data() }
        guard let fileOffset = off_t(exactly: offset) else {
            throw WorkspaceFailure.unavailable("The media byte range is out of bounds.")
        }

        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var completed = 0
            while completed < count {
                let result = pread(
                    fileDescriptor, baseAddress.advanced(by: completed), count - completed,
                    fileOffset + off_t(completed))
                if result < 0, errno == EINTR { continue }
                guard result > 0 else {
                    if result < 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                    throw WorkspaceFailure.unavailable("The media file changed during a range read.")
                }
                completed += result
            }
        }
        try validateSourceIdentity()
        return data
    }

    private func validateSourceIdentity() throws {
        var openedRoot = stat()
        var currentRoot = stat()
        guard fstat(rootDescriptor, &openedRoot) == 0, lstat(root.path, &currentRoot) == 0,
            openedRoot.st_dev == rootDevice, openedRoot.st_ino == rootInode,
            UInt64(openedRoot.st_dev) == expectedRootIdentity.device,
            UInt64(openedRoot.st_ino) == expectedRootIdentity.inode,
            currentRoot.st_dev == rootDevice, currentRoot.st_ino == rootInode,
            currentRoot.st_mode & S_IFMT == S_IFDIR
        else { throw WorkspaceFailure.workspaceRootChanged }

        var parent = dup(rootDescriptor)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { closeDescriptor(parent) }
        for identity in ancestorIdentities {
            let child = openat(
                parent, identity.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else {
                throw WorkspaceFailure.unavailable("A parent folder changed during media access.")
            }
            var info = stat()
            let matches =
                fstat(child, &info) == 0 && info.st_dev == identity.device && info.st_ino == identity.inode
            closeDescriptor(parent)
            parent = child
            guard matches else {
                throw WorkspaceFailure.unavailable("A parent folder changed during media access.")
            }
        }

        var currentFile = stat()
        var openedFile = stat()
        guard fstat(fileDescriptor, &openedFile) == 0,
            fstatat(directoryDescriptor, fileName, &currentFile, AT_SYMLINK_NOFOLLOW) == 0,
            currentFile.st_dev == initialFileInfo.st_dev,
            currentFile.st_ino == initialFileInfo.st_ino,
            currentFile.st_mode & S_IFMT == S_IFREG,
            Self.sameContentMetadata(openedFile, initialFileInfo),
            Self.sameContentMetadata(currentFile, initialFileInfo)
        else {
            throw WorkspaceFailure.unavailable("The media file changed during preview.")
        }
    }

    private static func sameContentMetadata(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_size == rhs.st_size
            && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
            && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
            && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
            && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
    }
}

/// A bounded observation, not a filesystem transaction. Watch events drive subsequent reads.
enum StableFileReader {
    private struct DirectoryIdentity {
        let name: String
        let device: dev_t
        let inode: ino_t
    }
    static func read(in root: URL, path: String, limit: Int) throws -> Data {
        try read(in: root, path: path, limit: limit, expectedRootIdentity: nil, afterTraversal: {})
    }

    static func read(in root: URL, path: String, limit: Int, afterTraversal: () throws -> Void) throws -> Data
    {
        try read(
            in: root, path: path, limit: limit, expectedRootIdentity: nil,
            afterTraversal: afterTraversal)
    }

    static func read(
        in root: URL, path: String, limit: Int, expectedRootIdentity: WorkspaceRootIdentity?,
        afterTraversal: () throws -> Void = {}
    ) throws -> Data {
        let parts = try WorkspaceRelativePath.components(of: path)
        let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootDescriptor >= 0 else {
            if expectedRootIdentity != nil { throw rootIdentityLookupFailure(errno) }
            throw WorkspaceFailure.unavailable("The opened folder is no longer available.")
        }
        defer { closeDescriptor(rootDescriptor) }
        try verifyRootIdentity(at: root, descriptor: rootDescriptor, expected: expectedRootIdentity)
        var directory = dup(rootDescriptor)
        guard directory >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { closeDescriptor(directory) }
        var ancestors: [DirectoryIdentity] = []
        for component in parts.dropLast() {
            let next = openat(directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let failure = errno
                if failure == ENOTDIR {
                    var entry = stat()
                    if fstatat(directory, component, &entry, AT_SYMLINK_NOFOLLOW) == 0,
                        entry.st_mode & S_IFMT == S_IFREG
                    {
                        try verifyDirectoryChain(
                            root: root, descriptor: rootDescriptor, ancestors: ancestors,
                            expectedRootIdentity: expectedRootIdentity)
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTDIR))
                    }
                }
                if failure == ELOOP || failure == ENOTDIR {
                    throw WorkspaceFailure.unavailable(
                        "A parent folder is a symbolic link or is no longer a directory.")
                }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
            }
            var info = stat()
            guard fstat(next, &info) == 0 else {
                let failure = errno
                closeDescriptor(next)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
            }
            ancestors.append(
                DirectoryIdentity(name: component, device: info.st_dev, inode: info.st_ino))
            closeDescriptor(directory)
            directory = next
        }
        guard let name = parts.last else {
            throw WorkspaceFailure.unavailable("The file path is outside the opened folder.")
        }
        try afterTraversal()
        let result: Result<Data, any Error>
        do { result = .success(try read(directory: directory, name: name, limit: limit)) } catch {
            result = .failure(error)
        }
        try verifyDirectoryChain(
            root: root, descriptor: rootDescriptor, ancestors: ancestors,
            expectedRootIdentity: expectedRootIdentity)
        return try result.get()
    }

    static func rootIdentity(at root: URL) throws -> WorkspaceRootIdentity {
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw rootIdentityLookupFailure(errno)
        }
        defer { closeDescriptor(descriptor) }
        var opened = stat()
        var path = stat()
        // Resolving "." from the opened descriptor also verifies directory search permission.
        // A directory can permit listing names while denying access to every listed file.
        guard fstatat(descriptor, ".", &opened, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw rootIdentityLookupFailure(errno)
        }
        guard lstat(root.path, &path) == 0 else {
            throw rootIdentityLookupFailure(errno)
        }
        guard opened.st_dev == path.st_dev, opened.st_ino == path.st_ino,
            path.st_mode & S_IFMT == S_IFDIR
        else {
            throw WorkspaceFailure.workspaceRootChangedWhileOpening
        }
        return WorkspaceRootIdentity(device: UInt64(opened.st_dev), inode: UInt64(opened.st_ino))
    }

    static func openReadLease(
        in root: URL, path: String, expectedRootIdentity: WorkspaceRootIdentity?
    ) throws -> VerifiedFileReadLease {
        let parts = try WorkspaceRelativePath.components(of: path)

        let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootDescriptor >= 0 else {
            if expectedRootIdentity != nil { throw rootIdentityLookupFailure(errno) }
            throw WorkspaceFailure.unavailable("The opened folder is no longer available.")
        }
        var keepRootDescriptor = false
        defer { if !keepRootDescriptor { closeDescriptor(rootDescriptor) } }

        var rootInfo = stat()
        var rootPathInfo = stat()
        guard fstat(rootDescriptor, &rootInfo) == 0, lstat(root.path, &rootPathInfo) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard rootInfo.st_dev == rootPathInfo.st_dev, rootInfo.st_ino == rootPathInfo.st_ino,
            rootInfo.st_mode & S_IFMT == S_IFDIR
        else { throw WorkspaceFailure.workspaceRootChanged }
        let identity = WorkspaceRootIdentity(
            device: UInt64(rootInfo.st_dev), inode: UInt64(rootInfo.st_ino))
        if let expectedRootIdentity, expectedRootIdentity != identity {
            throw WorkspaceFailure.workspaceRootChanged
        }

        var directory = dup(rootDescriptor)
        guard directory >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var keepDirectoryDescriptor = false
        defer { if !keepDirectoryDescriptor { closeDescriptor(directory) } }
        var ancestors: [(name: String, device: dev_t, inode: ino_t)] = []
        for component in parts.dropLast() {
            let next = openat(
                directory, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let failure = errno
                if failure == ELOOP || failure == ENOTDIR {
                    throw WorkspaceFailure.unavailable(
                        "A parent folder is a symbolic link or is no longer a directory.")
                }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
            }
            var info = stat()
            guard fstat(next, &info) == 0 else {
                let failure = errno
                closeDescriptor(next)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
            }
            ancestors.append((component, info.st_dev, info.st_ino))
            closeDescriptor(directory)
            directory = next
        }

        guard let fileName = parts.last else {
            throw WorkspaceFailure.unavailable("The file path is outside the opened folder.")
        }
        let fileDescriptor = openat(
            directory, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fileDescriptor >= 0 else {
            let failure = errno
            if failure == ELOOP {
                throw WorkspaceFailure.unavailable("Symbolic links cannot be opened as files.")
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
        }
        var keepFileDescriptor = false
        defer { if !keepFileDescriptor { closeDescriptor(fileDescriptor) } }
        var fileInfo = stat()
        var pathInfo = stat()
        guard fstat(fileDescriptor, &fileInfo) == 0,
            fstatat(directory, fileName, &pathInfo, AT_SYMLINK_NOFOLLOW) == 0
        else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard fileInfo.st_mode & S_IFMT == S_IFREG,
            pathInfo.st_dev == fileInfo.st_dev, pathInfo.st_ino == fileInfo.st_ino,
            fileInfo.st_size >= 0,
            Self.sameContentMetadata(fileInfo, pathInfo)
        else { throw WorkspaceFailure.unavailable("Only stable regular files can be previewed.") }

        let lease = VerifiedFileReadLease(
            rootDescriptor: rootDescriptor, directoryDescriptor: directory,
            fileDescriptor: fileDescriptor, root: root,
            expectedRootIdentity: identity, rootInfo: rootInfo,
            ancestorIdentities: ancestors, fileName: fileName, initialFileInfo: fileInfo)
        keepRootDescriptor = true
        keepDirectoryDescriptor = true
        keepFileDescriptor = true
        return lease
    }

    static func validateRootIdentity(at root: URL, expected: WorkspaceRootIdentity) throws {
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw rootIdentityLookupFailure(errno)
        }
        defer { closeDescriptor(descriptor) }
        try verifyRootIdentity(at: root, descriptor: descriptor, expected: expected)
    }

    private static func verifyRootIdentity(
        at root: URL, descriptor: Int32, expected: WorkspaceRootIdentity?
    ) throws {
        var opened = stat()
        var path = stat()
        guard fstat(descriptor, &opened) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard lstat(root.path, &path) == 0 else {
            throw rootIdentityLookupFailure(errno)
        }
        let matchesExpected =
            expected.map {
                UInt64(opened.st_dev) == $0.device && UInt64(opened.st_ino) == $0.inode
            } ?? true
        guard opened.st_dev == path.st_dev, opened.st_ino == path.st_ino,
            path.st_mode & S_IFMT == S_IFDIR, matchesExpected
        else {
            if expected != nil { throw WorkspaceFailure.workspaceRootChanged }
            throw WorkspaceFailure.unavailable(
                "The file is changing during reading. Waiting for the next update.")
        }
    }

    private static func rootIdentityLookupFailure(_ code: Int32) -> WorkspaceFailure {
        if code == ENOENT || code == ENOTDIR {
            return .workspaceRootTemporarilyUnavailable
        }
        if code == ELOOP {
            return .workspaceRootChanged
        }
        if code == EACCES || code == EPERM {
            return .unavailable("Loffo needs permission to read this folder.")
        }
        return .unavailable("The opened folder identity could not be verified.")
    }

    private static func verifyDirectoryChain(
        root: URL, descriptor: Int32, ancestors: [DirectoryIdentity],
        expectedRootIdentity: WorkspaceRootIdentity?
    ) throws {
        func verifyRoot() throws {
            try verifyRootIdentity(at: root, descriptor: descriptor, expected: expectedRootIdentity)
        }
        try verifyRoot()
        var parent = dup(descriptor)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { closeDescriptor(parent) }
        for identity in ancestors {
            let next = openat(parent, identity.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                throw WorkspaceFailure.unavailable(
                    "The file is changing during reading. Waiting for the next update.")
            }
            var info = stat()
            let matches =
                fstat(next, &info) == 0 && info.st_dev == identity.device && info.st_ino == identity.inode
            closeDescriptor(parent)
            parent = next
            guard matches else {
                throw WorkspaceFailure.unavailable(
                    "The file is changing during reading. Waiting for the next update.")
            }
        }
        try verifyRoot()
    }

    private static func read(directory: Int32, name: String, limit: Int) throws -> Data {
        for _ in 0..<3 {
            let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else {
                let failure = errno
                if failure == ELOOP {
                    throw WorkspaceFailure.unavailable("Symbolic links cannot be opened as files.")
                }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            var before = stat()
            guard fstat(descriptor, &before) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            if before.st_mode & S_IFMT == S_IFDIR {
                var current = stat()
                guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                    current.st_dev == before.st_dev, current.st_ino == before.st_ino
                else { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EISDIR))
            }
            guard before.st_mode & S_IFMT == S_IFREG else {
                throw WorkspaceFailure.unavailable("Only regular files can be opened in this prototype.")
            }
            guard before.st_size <= limit else { throw WorkspaceFailure.tooLarge }
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw WorkspaceFailure.tooLarge }
            var after = stat()
            var currentPath = stat()
            guard fstat(descriptor, &after) == 0,
                fstatat(directory, name, &currentPath, AT_SYMLINK_NOFOLLOW) == 0
            else { continue }
            if sameContentMetadata(before, after), after.st_dev == currentPath.st_dev,
                after.st_ino == currentPath.st_ino, data.count == Int(after.st_size)
            {
                return data
            }
        }
        throw WorkspaceFailure.unavailable(
            "The file is changing during reading. Waiting for the next update.")
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { closeDescriptor(directory) }
        return try read(directory: directory, name: url.lastPathComponent, limit: limit)
    }

    private static func sameContentMetadata(_ a: stat, _ b: stat) -> Bool {
        a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec
            && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
            && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec
            && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
}
