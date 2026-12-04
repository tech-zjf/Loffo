import Foundation
import Security

struct IntegrityReport: Encodable {
    let status: String
    let trustEvaluated: Bool
    let checks: [String]
}

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: verify-bundle-integrity.swift <app-bundle>\n", stderr)
    exit(2)
}

let bundleURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
var staticCode: SecStaticCode?
let createStatus = SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode)
guard createStatus == errSecSuccess, let staticCode else {
    fputs("Could not create a static code reference: \(createStatus)\n", stderr)
    exit(1)
}

let checks = [
    "all-architectures", "nested-code", "strict-seal", "app-like-layout", "contained-symlinks",
]
let flags = SecCSFlags(
    rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate
        | kSecCSRestrictToAppLike | kSecCSRestrictSymlinks)
let status = SecStaticCodeCheckValidity(staticCode, flags, nil)
guard status == errSecSuccess else {
    fputs("Bundle signature integrity validation failed: \(status)\n", stderr)
    exit(1)
}

let report = IntegrityReport(status: "valid", trustEvaluated: false, checks: checks)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
FileHandle.standardOutput.write(try encoder.encode(report))
FileHandle.standardOutput.write(Data([0x0A]))
