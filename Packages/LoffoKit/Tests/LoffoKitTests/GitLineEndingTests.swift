import Foundation
import LoffoDomain
import Testing

@testable import LoffoInfrastructure

private enum GitLineEndingRule: String, CaseIterable, Sendable {
    case textEOL
    case autoCRLF
    case literal

    var attributes: String? {
        switch self {
        case .textEOL: "sample.txt text eol=crlf\n"
        case .autoCRLF: nil
        case .literal: "sample.txt -text\n"
        }
    }
}

@Test(arguments: GitLineEndingRule.allCases)
private func gitLineEndingRulesPreserveReadingAndReportExplicitComparisonLimits(
    rule: GitLineEndingRule
) async throws {
    let fixture = try GitLineEndingFixture()
    let file = fixture.root.appendingPathComponent("sample.txt")
    let crlf = Data("unchanged value\r\nsecond line\r\n".utf8)
    let lf = Data("unchanged value\nsecond line\n".utf8)
    let changed = Data("different and longer value\r\nsecond line\r\n".utf8)
    if rule == .textEOL { print("G2 Git executable: \(fixture.executable.path) (\(try fixture.version()))") }
    try fixture.run(["config", "--local", "core.autocrlf", rule == .textEOL ? "false" : "true"])
    if let attributes = rule.attributes {
        try attributes.write(
            to: fixture.root.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
    }
    try crlf.write(to: file, options: .atomic)
    try fixture.run(["add", "--", "."])
    try fixture.run(["commit", "-m", "line ending baseline"])
    #expect(try fixture.run(["show", "HEAD:sample.txt"]) == (rule == .literal ? crlf : lf))

    let workspace = LocalWorkspace(gitExecutable: fixture.wrapper, environment: fixture.environment)
    for (working, expected) in [
        (lf, rule == .literal ? ["sample.txt"] : []),
        (crlf, []),
        (changed, ["sample.txt"]),
    ] {
        try working.write(to: file, options: .atomic)
        workspace.invalidateRepositoryScans(in: fixture.root)
        let ordinaryChanges = String(
            decoding: try fixture.run(["diff", "--no-ext-diff", "--no-textconv", "--name-only", "-z", "HEAD"]
            ),
            as: UTF8.self
        ).split(separator: "\0").map(String.init)
        #expect(ordinaryChanges == expected)
        let listing = try await workspace.changes(in: fixture.root)
        #expect(listing.files.map(\.path) == ordinaryChanges)
        #expect(!listing.isLimited)
        let snapshot = try await workspace.read(in: fixture.root, path: "sample.txt", allowMissing: false)
        #expect(Data(snapshot.text.utf8) == working)

        if rule == .literal || working != lf {
            do {
                _ = try await workspace.baseline(
                    in: fixture.root, path: "sample.txt", workingText: snapshot.text)
                Issue.record("An unvalidated CRLF input must have an explicit comparison limit")
            } catch let failure as WorkspaceFailure {
                guard case .unsupportedComparison = failure else {
                    Issue.record("Expected a CRLF comparison limit, got \(failure)")
                    continue
                }
            }
        } else {
            let comparison = try await workspace.baseline(
                in: fixture.root, path: "sample.txt", workingText: snapshot.text)
            #expect(Data(comparison.before.utf8) == lf)
            #expect(Data(comparison.after.utf8) == lf)
        }
    }
}

private struct GitLineEndingFixture {
    private let directory: TemporaryFolder
    let root: URL
    let executable: URL
    let wrapper: URL
    let environment: [String: String]

    init() throws {
        let directory = try TemporaryFolder()
        self.directory = directory
        root = directory.url.appendingPathComponent("repository", isDirectory: true)
        wrapper = directory.url.appendingPathComponent("isolated-git")
        let candidates = [
            ProcessInfo.processInfo.environment["LOFFO_GIT_EXECUTABLE"],
            "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
            "/Library/Developer/CommandLineTools/usr/bin/git", "/opt/homebrew/bin/git",
        ].compactMap { $0 }
        let gitPath = try #require(candidates.first { FileManager.default.isExecutableFile(atPath: $0) })
        executable = URL(fileURLWithPath: gitPath).resolvingSymlinksInPath()
        environment = [
            "HOME": directory.url.path,
            "XDG_CONFIG_HOME": directory.url.appendingPathComponent("config").path,
            "PATH": "/usr/bin:/bin",
            "LOFFO_TEST_REAL_GIT": executable.path,
        ]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        // Set these inside the wrapper after GitRunner strips inherited GIT_* variables.
        try """
        #!/bin/sh
        export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1
        exec "$LOFFO_TEST_REAL_GIT" "$@"
        """.write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        try run(["init", "-q"])
        try run(["config", "--local", "user.name", "Loffo Test"])
        try run(["config", "--local", "user.email", "test@example.invalid"])
    }

    func version() throws -> String {
        String(decoding: try run(["--version"]), as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    @discardableResult
    func run(_ arguments: [String]) throws -> Data {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = wrapper
        process.currentDirectoryURL = root
        process.environment = environment
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try #require(
            process.terminationStatus == 0, "Git fixture command failed: \(arguments.joined(separator: " "))")
        return output
    }
}
