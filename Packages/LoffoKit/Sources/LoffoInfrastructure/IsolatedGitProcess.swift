import Darwin
import Foundation
import LoffoDomain

/// The unreaped leader reserves its process-group ID until group cleanup has been signalled.
enum IsolatedGitProcess {
    static let defaultTimeoutNanoseconds: UInt64 = 3_000_000_000
    static func run(
        executable: URL, root: URL, arguments: [String], environment: [String: String], limit: Int,
        input: GitProcessInput? = nil, timeoutNanoseconds: UInt64 = defaultTimeoutNanoseconds,
        isCancelled: @Sendable () -> Bool
    ) throws -> CommandOutput {
        guard limit >= 0, limit < Int.max else { throw WorkspaceFailure.tooLarge }
        let output = Pipe()
        let error = Pipe()
        defer {
            try? output.fileHandleForReading.close()
            try? output.fileHandleForWriting.close()
            try? error.fileHandleForReading.close()
            try? error.fileHandleForWriting.close()
        }
        for handle in [
            output.fileHandleForReading, output.fileHandleForWriting,
            error.fileHandleForReading, error.fileHandleForWriting,
        ] {
            let descriptorFlags = fcntl(handle.fileDescriptor, F_GETFD)
            guard descriptorFlags >= 0,
                fcntl(handle.fileDescriptor, F_SETFD, descriptorFlags | FD_CLOEXEC) == 0
            else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        for handle in [output.fileHandleForReading, error.fileHandleForReading] {
            let flags = fcntl(handle.fileDescriptor, F_GETFL)
            guard flags >= 0, fcntl(handle.fileDescriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        var actions: posix_spawn_file_actions_t?
        try checked(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        if #available(macOS 26.0, *) {
            try checked(posix_spawn_file_actions_addchdir(&actions, root.path))
        } else {
            try checked(posix_spawn_file_actions_addchdir_np(&actions, root.path))
        }
        let channel = try input.map(GitInputChannel.init)
        if let channel {
            try checked(
                posix_spawn_file_actions_adddup2(&actions, channel.reader.fileDescriptor, STDIN_FILENO))
            try checked(posix_spawn_file_actions_addclose(&actions, channel.reader.fileDescriptor))
            try checked(posix_spawn_file_actions_addclose(&actions, channel.writerFD))
        } else {
            try checked(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        }
        for (pipe, destination) in [(output, STDOUT_FILENO), (error, STDERR_FILENO)] {
            try checked(
                posix_spawn_file_actions_adddup2(
                    &actions, pipe.fileHandleForWriting.fileDescriptor, destination))
            try checked(posix_spawn_file_actions_addclose(&actions, pipe.fileHandleForReading.fileDescriptor))
            try checked(posix_spawn_file_actions_addclose(&actions, pipe.fileHandleForWriting.fileDescriptor))
        }
        var attributes: posix_spawnattr_t?
        try checked(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        try checked(posix_spawnattr_setpgroup(&attributes, 0))
        try checked(posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)))
        let argumentStrings = [executable.path] + arguments
        let environmentStrings = environment.map { "\($0.key)=\($0.value)" }
        guard (argumentStrings + environmentStrings).allSatisfy({ !$0.utf8.contains(0) }) else {
            throw WorkspaceFailure.unavailable("Git received an invalid argument or environment value.")
        }
        var argv = argumentStrings.map { strdup($0) }
        var envp = environmentStrings.map { strdup($0) }
        defer {
            for argument in argv { free(argument) }
            for value in envp { free(value) }
        }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOMEM))
        }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        try checked(posix_spawn(&pid, executable.path, &actions, &attributes, &argv, &envp))
        try? output.fileHandleForWriting.close()
        try? error.fileHandleForWriting.close()
        try? channel?.reader.close()
        var stdout = Data()
        var stderr = Data()
        var readBuffer = [UInt8](repeating: 0, count: 16 * 1_024)
        var outputOpen = true
        var errorOpen = true
        let start = DispatchTime.now().uptimeNanoseconds
        let (sum, overflow) = start.addingReportingOverflow(timeoutNanoseconds)
        let deadline = overflow ? UInt64.max : sum
        func stopWithinGracePeriod() {
            kill(-pid, SIGTERM)
            let graceDeadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
            while DispatchTime.now().uptimeNanoseconds < graceDeadline {
                var termination = siginfo_t()
                let result = waitid(P_PID, id_t(pid), &termination, WEXITED | WNOHANG | WNOWAIT)
                if result == 0 {
                    if termination.si_pid == pid { return }
                } else if errno != EINTR {
                    return
                }
                usleep(10_000)
            }
        }
        func rejectLockedInput(_ rejection: Error) -> Bool {
            guard let channel, !channel.didSendRequest, channel.deferredError == nil,
                let lockURL = channel.waitingLockURL
            else { return false }
            guard GitIndexLockOwnership.inspect(processID: pid, lockURL: lockURL) != .absent else {
                return false
            }
            channel.abort(rejection)
            return true
        }
        var exceeded = false
        var cancelled = false
        var exchangeError: Error?
        var waitError: Int32?
        var info = siginfo_t()
        while true {
            do {
                try drain(
                    output.fileHandleForReading.fileDescriptor, into: &stdout, buffer: &readBuffer,
                    open: &outputOpen,
                    limit: channel?.awaitingHeader == true ? min(limit, GitProcessInput.headerLimit) : limit
                )
                try drain(
                    error.fileHandleForReading.fileDescriptor, into: &stderr, buffer: &readBuffer,
                    open: &errorOpen,
                    limit: 64 * 1_024)
            } catch let error as NSError {
                waitError = Int32(error.code)
                break
            }
            cancelled = isCancelled()
            if cancelled,
                !(channel?.mustFinishAfterFirstWrite == true && channel?.didSendRequest == true)
            {
                if rejectLockedInput(CancellationError()) {
                    cancelled = false
                } else {
                    stopWithinGracePeriod()
                    break
                }
            }
            if DispatchTime.now().uptimeNanoseconds > deadline || stdout.count > limit
                || stderr.count > 64 * 1_024
            {
                exceeded = true
                if !rejectLockedInput(
                    WorkspaceFailure.unavailable("Git exceeded the prototype's time or output budget."))
                {
                    stopWithinGracePeriod()
                    break
                }
            }
            if let channel, channel.awaitingLock, let lockURL = channel.waitingLockURL {
                switch GitIndexLockOwnership.inspect(processID: pid, lockURL: lockURL) {
                case .absent:
                    break
                case .owned:
                    channel.prepareAfterLock(processID: pid)
                case .notOwned:
                    channel.abort(
                        WorkspaceFailure.unavailable(
                            "Another process owns the Git index lock.")
                    )
                case .unavailable:
                    channel.abort(
                        WorkspaceFailure.unavailable(
                            "Git index lock ownership could not be verified.")
                    )
                }
            }
            if exchangeError != nil { break }
            cancelled = isCancelled()
            if cancelled,
                !(channel?.mustFinishAfterFirstWrite == true && channel?.didSendRequest == true)
            {
                if rejectLockedInput(CancellationError()) {
                    cancelled = false
                } else {
                    stopWithinGracePeriod()
                    break
                }
            }
            if DispatchTime.now().uptimeNanoseconds > deadline {
                exceeded = true
                if !rejectLockedInput(
                    WorkspaceFailure.unavailable("Git exceeded the prototype's time or output budget."))
                {
                    stopWithinGracePeriod()
                    break
                }
            }
            if channel?.awaitingLock != true {
                do {
                    let isAbortRecord = channel?.deferredError != nil
                    let transactionStarted =
                        channel?.mustFinishAfterFirstWrite == true
                        && channel?.didSendRequest == true
                    try channel?.advance(stdout: stdout) {
                        isAbortRecord || transactionStarted
                            || (!isCancelled() && DispatchTime.now().uptimeNanoseconds <= deadline)
                    }
                } catch {
                    exchangeError = error
                }
            }
            if exchangeError != nil {
                break
            }
            // A header callback may also consume the budget before its response can be sent.
            cancelled = isCancelled()
            if cancelled,
                !(channel?.mustFinishAfterFirstWrite == true && channel?.didSendRequest == true)
            {
                if rejectLockedInput(CancellationError()) {
                    cancelled = false
                } else {
                    stopWithinGracePeriod()
                    break
                }
            }
            if DispatchTime.now().uptimeNanoseconds > deadline {
                exceeded = true
                if !rejectLockedInput(
                    WorkspaceFailure.unavailable("Git exceeded the prototype's time or output budget."))
                {
                    stopWithinGracePeriod()
                    break
                }
            }
            info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) != 0 {
                if errno == EINTR { continue }
                waitError = errno
                break
            }
            if info.si_pid == pid { break }
            var descriptors = [
                pollfd(
                    fd: outputOpen ? output.fileHandleForReading.fileDescriptor : -1, events: Int16(POLLIN),
                    revents: 0),
                pollfd(
                    fd: errorOpen ? error.fileHandleForReading.fileDescriptor : -1, events: Int16(POLLIN),
                    revents: 0),
            ]
            if let fd = channel?.pollFD {
                descriptors.append(pollfd(fd: fd, events: Int16(POLLOUT), revents: 0))
            }
            if poll(&descriptors, nfds_t(descriptors.count), 25) < 0 && errno != EINTR {
                waitError = errno
                break
            }
        }
        if waitError == ECHILD { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ECHILD)) }
        if exchangeError != nil { stopWithinGracePeriod() }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, 0)
            if result == pid { break }
            if result < 0 && errno == EINTR { continue }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var pipeCleanupExpired = false
        if waitError == nil, !exceeded, exchangeError == nil {
            let cleanupStart = DispatchTime.now().uptimeNanoseconds
            let (cleanupSum, cleanupOverflow) = cleanupStart.addingReportingOverflow(1_000_000_000)
            let cleanupDeadline = cleanupOverflow ? UInt64.max : cleanupSum
            while outputOpen || errorOpen {
                do {
                    try drain(
                        output.fileHandleForReading.fileDescriptor, into: &stdout, buffer: &readBuffer,
                        open: &outputOpen,
                        limit: limit)
                    try drain(
                        error.fileHandleForReading.fileDescriptor, into: &stderr, buffer: &readBuffer,
                        open: &errorOpen,
                        limit: 64 * 1_024)
                } catch let error as NSError {
                    waitError = Int32(error.code)
                    break
                }
                if !outputOpen && !errorOpen { break }
                if stdout.count > limit || stderr.count > 64 * 1_024 { break }
                if DispatchTime.now().uptimeNanoseconds >= cleanupDeadline {
                    pipeCleanupExpired = true
                    break
                }
                var descriptors = [
                    pollfd(
                        fd: outputOpen ? output.fileHandleForReading.fileDescriptor : -1,
                        events: Int16(POLLIN), revents: 0),
                    pollfd(
                        fd: errorOpen ? error.fileHandleForReading.fileDescriptor : -1,
                        events: Int16(POLLIN), revents: 0),
                ]
                if poll(&descriptors, nfds_t(descriptors.count), 25) < 0 && errno != EINTR {
                    waitError = errno
                    break
                }
            }
        }
        if let exchangeError { throw exchangeError }
        if let deferredError = channel?.deferredError { throw deferredError }
        if cancelled || isCancelled(),
            !(channel?.mustFinishAfterFirstWrite == true && channel?.didSendRequest == true)
        {
            throw CancellationError()
        }
        if let waitError { throw NSError(domain: NSPOSIXErrorDomain, code: Int(waitError)) }
        if exceeded {
            throw WorkspaceFailure.unavailable("Git exceeded the prototype's time or output budget.")
        }
        if pipeCleanupExpired {
            throw WorkspaceFailure.unavailable("Git left output pipes open after process-group cleanup.")
        }
        // Bytes written between the last drain and leader exit still belong to this command.
        try drain(
            output.fileHandleForReading.fileDescriptor, into: &stdout, buffer: &readBuffer,
            open: &outputOpen, limit: limit)
        try drain(
            error.fileHandleForReading.fileDescriptor, into: &stderr, buffer: &readBuffer,
            open: &errorOpen, limit: 64 * 1_024)
        guard stdout.count <= limit, stderr.count <= 64 * 1_024 else { throw WorkspaceFailure.tooLarge }
        let exitStatus = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        if exitStatus == 0, channel?.completed == false {
            throw WorkspaceFailure.unavailable("Git returned an incomplete protocol response.")
        }
        return CommandOutput(
            status: exitStatus, data: stdout, error: String(decoding: stderr.prefix(4096), as: UTF8.self))
    }

    private static func drain(
        _ fd: Int32, into data: inout Data, buffer: inout [UInt8], open: inout Bool, limit: Int
    ) throws {
        guard open else { return }
        while data.count <= limit {
            let capacity = min(buffer.count, limit + 1 - data.count)
            let count = Darwin.read(fd, &buffer, capacity)
            if count > 0 {
                data.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count == 0 {
                open = false
                return
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func checked(_ code: Int32) throws {
        guard code == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
    }
}
