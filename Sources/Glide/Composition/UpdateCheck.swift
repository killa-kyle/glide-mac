import SwiftUI

struct GlideRelease: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool

    enum Failure: Error { case invalidRelease, unavailable }

    func newerVersion(than installed: String) throws -> String? {
        let version = String(tag_name.dropFirst())
        func parts(_ value: String) throws -> [Int] {
            let fields = value.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = fields.compactMap { Int($0) }
            guard fields.count == 3, numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
                  numbers.map(String.init).joined(separator: ".") == value else {
                throw Failure.invalidRelease
            }
            return numbers
        }
        guard !draft, !prerelease, tag_name.hasPrefix("v") else { throw Failure.invalidRelease }
        return try parts(installed).lexicographicallyPrecedes(parts(version)) ? version : nil
    }

    static func latest() async throws -> Self {
        let endpoint = URL(string: "https://api.github.com/repos/killa-kyle/glide-mac/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Glide-Mac", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

struct UpdateCommand: Commands {
    @State private var checking = false

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(checking ? "Checking for Updates…" : "Check for Updates…") {
                checking = true
                Task { @MainActor in
                    defer { checking = false }
                    await check()
                }
            }.disabled(checking)
        }
    }

    @MainActor private func check() async {
        let alert = NSAlert()
        let releases = URL(string: "https://github.com/killa-kyle/glide-mac/releases")!
        var destination: URL?
        do {
            guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            else { throw GlideRelease.Failure.invalidRelease }
            let latest = try await GlideRelease.latest()
            if let version = try latest.newerVersion(than: installed) {
                alert.messageText = "Glide \(version) is available"
                alert.informativeText = "You have Glide \(installed). View the release on GitHub to download the update."
                destination = releases.appendingPathComponent("tag").appendingPathComponent(latest.tag_name)
                alert.addButton(withTitle: "View Update…")
                alert.addButton(withTitle: "Later")
            } else {
                alert.messageText = "Glide is up to date"
                alert.informativeText = "You’re running Glide \(installed)."
                alert.addButton(withTitle: "OK")
            }
        } catch {
            alert.messageText = "Couldn’t check for updates"
            alert.informativeText = "Try again later or check the releases on GitHub."
            destination = releases
            alert.addButton(withTitle: "View Releases…")
            alert.addButton(withTitle: "Cancel")
        }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, let destination {
            NSWorkspace.shared.open(destination)
        }
    }
}
