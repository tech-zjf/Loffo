import Darwin
import Foundation
import LoffoDomain

/// Bounded stdin for read-only Git plumbing protocols such as `cat-file --batch-command`.
struct GitProcessInput: Sendable {
    static let headerLimit = 256
    let request: Data
    let afterHeader: (@Sendable (Data) throws -> Data)?
    let mustFinishAfterFirstWrite: Bool
    let lockURL: URL?
    let afterLock: (@Sendable (pid_t, URL) throws -> Data)?
    let onFirstWrite: @Sendable () -> Void

    init(request: Data, afterHeader: (@Sendable (Data) throws -> Data)? = nil) {
        self.request = request
        self.afterHeader = afterHeader
        mustFinishAfterFirstWrite = false
        lockURL = nil
        afterLock = nil
        onFirstWrite = {}
    }

    init(
        waitingForLockAt lockURL: URL,
        onFirstWrite: @escaping @Sendable () -> Void = {},
        afterLock: @escaping @Sendable (pid_t, URL) throws -> Data
    ) {
        request = Data()
        afterHeader = nil
        mustFinishAfterFirstWrite = true
        self.lockURL = lockURL
        self.afterLock = afterLock
        self.onFirstWrite = onFirstWrite
    }
}

/// Only the launching worker owns this channel. The child gets the blocking endpoint as stdin.
final class GitInputChannel {
    private let writer: FileHandle
    let reader: FileHandle
    private var pending: Data
    private var offset = 0
    private let remainingBudget: Int
    private var afterHeader: (@Sendable (Data) throws -> Data)?
    private let lockURL: URL?
    private var afterLock: (@Sendable (pid_t, URL) throws -> Data)?
    private let onFirstWrite: @Sendable () -> Void
    let mustFinishAfterFirstWrite: Bool
    private(set) var deferredError: Error?
    private(set) var didSendRequest = false
    private var closed = false
    private(set) var completed = false

    init(_ input: GitProcessInput) throws {
        guard input.request.count <= TextLimits.bytes else { throw WorkspaceFailure.tooLarge }
        pending = input.request
        remainingBudget = TextLimits.bytes - input.request.count
        afterHeader = input.afterHeader
        mustFinishAfterFirstWrite = input.mustFinishAfterFirstWrite
        lockURL = input.lockURL
        afterLock = input.afterLock
        onFirstWrite = input.onFirstWrite
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Self.systemError() }
        writer = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        reader = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        var enabled: Int32 = 1
        let flags = fcntl(pair[0], F_GETFL)
        guard flags >= 0, fcntl(pair[0], F_SETFL, flags | O_NONBLOCK) == 0,
            setsockopt(
                pair[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
                == 0
        else { throw Self.systemError() }
        for fd in pair {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw Self.systemError() }
        }
    }

    var writerFD: Int32 { writer.fileDescriptor }
    var pollFD: Int32? { !closed && offset < pending.count ? writerFD : nil }
    var awaitingHeader: Bool { afterHeader != nil }
    var awaitingLock: Bool { afterLock != nil }
    var waitingLockURL: URL? { lockURL }

    func prepareAfterLock(processID: pid_t) {
        guard let lockURL, let afterLock else { return }
        do {
            let request = try afterLock(processID, lockURL)
            guard request.count <= TextLimits.bytes else { throw WorkspaceFailure.tooLarge }
            pending = request
            self.afterLock = nil
            offset = 0
        } catch {
            abort(error)
        }
    }

    func abort(_ error: Error) {
        guard !closed, deferredError == nil else { return }
        deferredError = error
        afterLock = nil
        afterHeader = nil
        // update-index rejects this malformed NUL record before it changes or installs the index.
        pending = Data([0])
        offset = 0
    }

    func advance(stdout: Data, maySend: @Sendable () -> Bool = { true }) throws {
        guard !closed else { return }
        if offset == pending.count, let afterHeader {
            guard stdout.count <= GitProcessInput.headerLimit else { throw WorkspaceFailure.tooLarge }
            guard let newline = stdout.firstIndex(of: 10) else { return }
            guard newline == stdout.index(before: stdout.endIndex) else {
                throw WorkspaceFailure.unavailable("Git returned an incomplete protocol response.")
            }
            pending = try afterHeader(Data(stdout[..<newline]))
            guard pending.count <= remainingBudget else { throw WorkspaceFailure.tooLarge }
            self.afterHeader = nil
            offset = 0
        }
        guard maySend() else { return }
        if offset < pending.count {
            let bytes = pending
            let startOffset = offset
            let fd = writerFD
            let sent = bytes.withUnsafeBytes { buffer -> Int in
                guard let start = buffer.baseAddress else { return 0 }
                return Darwin.send(
                    fd, start.advanced(by: startOffset), min(bytes.count - startOffset, 64 * 1024), 0)
            }
            if sent < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
                guard errno == EPIPE || errno == ECONNRESET else { throw Self.systemError() }
                closed = true
                try writer.close()
                return
            }
            offset += sent
            if !didSendRequest {
                didSendRequest = true
                onFirstWrite()
            }
        }
        if offset == pending.count && afterHeader == nil {
            // Signal EOF even if another concurrent spawn briefly inherited a descriptor.
            _ = shutdown(writerFD, SHUT_WR)
            try writer.close()
            closed = true
            completed = true
        }
    }

    private static func systemError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}
