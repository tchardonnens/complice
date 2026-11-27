import XCTest

final class ChangelogTests: XCTestCase {
    func testTheAppVersionIsTheNewestChangelogEntryAndEveryVersionIsSemantic() throws {
        let version = try XCTUnwrap(Bundle(for: Self.self).infoDictionary?["CFBundleShortVersionString"] as? String)
        XCTAssertEqual(changelog.first?.version, version, "bump MARKETING_VERSION in project.yml and add a changelog entry together")
        let semver = try Regex(#"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$"#)
        for release in changelog {
            XCTAssertNotNil(release.version.wholeMatch(of: semver), "\(release.version) isn't major.minor.patch")
        }
        let parts = changelog.map { $0.version.split(separator: ".").map { Int($0)! } }
        XCTAssertTrue(zip(parts, parts.dropFirst()).allSatisfy { $0.lexicographicallyPrecedes($1) == false && $0 != $1 }, "newest first, no repeats")
    }
}
