import Foundation
import LoffoDomain
import Testing

@Test func packagedResourcesFindNestedBundlesBeforeUsingSwiftPMFallback() throws {
    let folder = try TemporaryFolder()
    let app = folder.url.appendingPathComponent("Relocated.app")
    let resources = app.appendingPathComponent("Contents/Resources")
    let name = "LoffoKit_LoffoSyntax"
    let nested = resources.appendingPathComponent("\(name).bundle")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let host = try #require(Bundle(url: app))
    var fallbackCalls = 0
    func fallback() -> Bundle {
        fallbackCalls += 1
        return host
    }

    let found = LoffoPackageResources.bundle(named: name, in: host, swiftPM: fallback())
    #expect(found.bundleURL.standardizedFileURL.path == nested.standardizedFileURL.path)
    #expect(fallbackCalls == 0)
    let absent = LoffoPackageResources.bundle(named: "Absent", in: host, swiftPM: fallback())
    #expect(absent === host)
    #expect(fallbackCalls == 1)
}
