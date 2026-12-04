import Darwin
import Foundation
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

@Suite struct GitProcessInputTests {
    private func script(_ source: String, in folder: TemporaryFolder) throws -> URL {
        let url = folder.url.appendingPathComponent("git-test")
        try Data(("#!/bin/sh\n" + source + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    @Test(arguments: ["sha1", "sha256"]) func hashArbitraryBytesAndReadExactBlobs(format: String) async throws
    {
        let fixture = try GitFixture(objectFormat: format)
        let root = fixture.folder.url
        let runner = GitRunner(executable: fixture.git)
        let url = root.appendingPathComponent("payload")
        let bytes = Data((0..<TextLimits.bytes).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: url)
        let expected = try fixture.runCapture(["hash-object", "--no-filters", "--", "payload"])
        let hash = try await runner.run(
            ["hash-object", "--stdin", "--no-filters"], at: root, limit: 80,
            input: GitProcessInput(request: bytes))
        #expect(hash.status == 0 && hash.data == expected)
        for content in ["", "审阅🙂\n", "first\nno final newline"] {
            try Data(content.utf8).write(to: url)
            let oid = String(
                decoding: try fixture.runCapture(["hash-object", "-w", "--", "payload"]).dropLast(),
                as: UTF8.self)
            #expect(try await runner.comparisonBlob(oid, at: root).text == content)
        }
        let tree = String(decoding: try fixture.runCapture(["write-tree"]).dropLast(), as: UTF8.self)
        for invalid in [tree, String(repeating: "0", count: tree.count), tree + "\ncontents HEAD"] {
            do {
                _ = try await runner.comparisonBlob(invalid, at: root)
                Issue.record("Invalid or missing blob accepted")
            } catch WorkspaceFailure.unavailable(let reason) {
                #expect(reason == "The baseline object is not available locally.")
            }
        }
    }

    @Test func oversizedBlobIsRejectedBeforeRequestingContents() async throws {
        let folder = try TemporaryFolder()
        let executable = try script(
            """
            read verb oid
            printf '%s blob %d\\n' "$oid" \(TextLimits.bytes + 1)
            if read second; then echo "$second" > unexpected; fi
            """, in: folder)
        let runner = GitRunner(executable: executable)
        do {
            _ = try await runner.comparisonBlob(String(repeating: "a", count: 40), at: folder.url)
            Issue.record("Oversized blob admitted")
        } catch WorkspaceFailure.tooLarge {}
        #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("unexpected").path))
    }

    @Test(arguments: ["mismatched", "truncated", "no-delimiter", "extra"])
    func malformedContentsAreRejected(fault: String) async throws {
        let folder = try TemporaryFolder()
        let executable = try script(
            """
            read verb oid
            printf '%s blob 2\\n' "$oid"
            read verb oid
            case \(fault) in
              mismatched) printf '%s blob 3\\nabc\\n' "$oid";;
              truncated) printf '%s blob 2\\na\\n' "$oid";;
              no-delimiter) printf '%s blob 2\\nab' "$oid";;
              extra) printf '%s blob 2\\nab\\nx' "$oid";;
            esac
            """, in: folder)
        do {
            _ = try await GitRunner(executable: executable).comparisonBlob(
                String(repeating: "a", count: 64), at: folder.url)
            Issue.record("Malformed contents accepted")
        } catch WorkspaceFailure.unavailable(let reason) {
            #expect(reason == "The baseline object is not available locally.")
        }
    }

    @Test(arguments: [0, 17]) func earlyInputClosurePreservesFailureStatus(status: Int) async throws {
        let folder = try TemporaryFolder()
        let executable = try script("exec 0<&-\necho rejected >&2\nexit \(status)", in: folder)
        let runner = GitRunner(executable: executable)
        do {
            let output = try await runner.run(
                [], at: folder.url, limit: 32,
                input: GitProcessInput(request: Data(repeating: 1, count: TextLimits.bytes)))
            #expect(status == 17 && output.status == 17 && output.error == "rejected\n")
        } catch WorkspaceFailure.unavailable(let reason) {
            #expect(status == 0 && reason == "Git returned an incomplete protocol response.")
        }
    }

    @Test(arguments: [true, false]) func cancellationReapsChildDuringExchange(waitForHeader: Bool)
        async throws
    {
        let folder = try TemporaryFolder()
        let executable = try script("echo $$ > ready\nexec /bin/sleep 30", in: folder)
        let runner = GitRunner(executable: executable, environment: nil, timeoutNanoseconds: 30_000_000_000)
        let input =
            waitForHeader
            ? GitProcessInput(request: Data("request\n".utf8)) { _ in Data() }
            : GitProcessInput(request: Data(repeating: 1, count: TextLimits.bytes))
        let task = Task { try await runner.run([], at: folder.url, limit: 300, input: input) }
        defer { task.cancel() }
        let ready = folder.url.appendingPathComponent("ready")
        for _ in 0..<2_000 where FileManager.default.contents(atPath: ready.path)?.isEmpty ?? true {
            try await Task.sleep(for: .milliseconds(5))
        }
        let pid = try #require(
            Int32(String(contentsOf: ready, encoding: .utf8).trimmingCharacters(in: .newlines)))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // Readers detach immediately. The worker retains the process and admission slot through reap.
        for _ in 0..<400 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func fragmentedHeaderAllowsExactlyOneContinuation() throws {
        let input = GitProcessInput(request: Data("one\n".utf8)) { header in
            #expect(header == Data("ready".utf8))
            return Data("two\n".utf8)
        }
        let channel = try GitInputChannel(input)
        try channel.advance(stdout: Data())
        #expect(try channel.reader.read(upToCount: 4) == Data("one\n".utf8))
        try channel.advance(stdout: Data("rea".utf8))
        #expect(channel.awaitingHeader && !channel.completed && channel.pollFD == nil)
        try channel.advance(stdout: Data("ready\n".utf8))
        #expect(try channel.reader.read(upToCount: 4) == Data("two\n".utf8))
        try channel.advance(stdout: Data("ready\n".utf8))
        #expect(channel.completed && !channel.awaitingHeader)
        #expect((try channel.reader.read(upToCount: 1))?.isEmpty ?? true)
    }

    @Test func timeoutWhileWaitingForReplyReapsChild() async throws {
        let folder = try TemporaryFolder()
        let executable = try script("read req\necho $$ > ready\nexec /bin/sleep 30", in: folder)
        let runner = GitRunner(executable: executable, environment: nil, timeoutNanoseconds: 1_000_000_000)
        let input = GitProcessInput(request: Data("request\n".utf8)) { _ in Data() }
        do {
            _ = try await runner.run([], at: folder.url, limit: 32, input: input)
            Issue.record("Missing reply completed")
        } catch WorkspaceFailure.unavailable(let reason) {
            #expect(reason == "Git exceeded the prototype's time or output budget.")
        }
        let ready = folder.url.appendingPathComponent("ready")
        let pid = try #require(
            Int32(String(contentsOf: ready, encoding: .utf8).trimmingCharacters(in: .newlines)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
    }

    @Test func inputBudgetIncludesContinuation() async throws {
        let folder = try TemporaryFolder()
        let executable = try script("read req\necho ok\ncat > /dev/null", in: folder)
        let runner = GitRunner(executable: executable)
        let tail = Data(repeating: 1, count: TextLimits.bytes)
        for input in [
            GitProcessInput(request: tail + Data([1])),
            GitProcessInput(request: Data("q\n".utf8)) { _ in tail },
        ] {
            do {
                _ = try await runner.run([], at: folder.url, limit: 64, input: input)
                Issue.record("Over-budget input accepted")
            } catch WorkspaceFailure.tooLarge {}
        }
    }
}
