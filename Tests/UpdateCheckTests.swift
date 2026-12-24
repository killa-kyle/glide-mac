import Foundation

@main struct UpdateCheckTests {
    static func main() async throws {
        let stable = GlideRelease(tag_name: "v0.5.10", draft: false, prerelease: false)
        let newer = try stable.newerVersion(than: "0.5.9")
        let same = try stable.newerVersion(than: "0.5.10")
        let older = try stable.newerVersion(than: "0.6.0")
        precondition(newer == "0.5.10" && same == nil && older == nil)
        for release in [
            GlideRelease(tag_name: "v1.0.0", draft: true, prerelease: false),
            GlideRelease(tag_name: "v1.0.0", draft: false, prerelease: true),
            GlideRelease(tag_name: "v1.0.0-beta", draft: false, prerelease: false),
            GlideRelease(tag_name: "v1.0.0/path", draft: false, prerelease: false)
        ] {
            do {
                _ = try release.newerVersion(than: "0.5.9")
                fatalError("Expected rejection")
            } catch GlideRelease.Failure.invalidRelease {}
        }
        if CommandLine.arguments.contains("--live") {
            let release = try await GlideRelease.latest()
            _ = try release.newerVersion(than: "0.5.14")
            print("Live stable release", release.tag_name)
        }
        print("Update checks passed")
    }
}
