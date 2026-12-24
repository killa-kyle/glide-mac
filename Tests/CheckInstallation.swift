import AppKit
import ImageIO

@main struct CheckInstallation {
    static func pixels(_ url: URL, size: Int) -> [UInt8] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == size, image.height == size else {
            fatalError("Missing or invalid icon rendition: \(url.lastPathComponent)")
        }
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: size, height: size,
                bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        return bytes
    }

    static func main() {
        let args = CommandLine.arguments
        let app = URL(fileURLWithPath: args[1])
        let bundle = Bundle(url: app)!
        precondition(FileManager.default.displayName(atPath: app.path) == "Glide")
        for key in ["CFBundleName", "CFBundleDisplayName"] {
            precondition(bundle.object(forInfoDictionaryKey: key) as? String == "Glide")
        }
        precondition(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String == "Glide.icns")
        let icons = URL(fileURLWithPath: args[2])
        let expected = URL(fileURLWithPath: args[3])
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
                let size = base * scale
                let actual = pixels(icons.appendingPathComponent(name), size: size)
                precondition(actual == pixels(expected.appendingPathComponent(name), size: size),
                             "Unexpected artwork in \(name)")
            }
        }

        // Exercise launch, cached relaunch, setup, failure and retry without
        // registering the temporary validation copy on the developer's Mac.
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var calls = 0
        func run(_ force: Bool = false, status: OSStatus = noErr) {
            AppRegistration.refresh(force: force, bundle: bundle, defaults: defaults) { url in
                precondition(url.path == app.path)
                calls += 1
                return status
            }
        }
        run()
        run()
        precondition(calls == 1)
        let key = "Glide.registeredInstallation"
        let saved = defaults.stringArray(forKey: key)!
        defaults.set(["/previous/Glide.app", saved[1], saved[2]], forKey: key)
        run()
        precondition(calls == 2)
        defaults.set([saved[0], saved[1], "older"], forKey: key)
        run()
        precondition(calls == 3)
        run(true, status: -1)
        run()
        precondition(calls == 5)
        run(true)
        precondition(calls == 6)
        print("Verified Glide name, ten icon renditions and registration lifecycle")
    }
}
