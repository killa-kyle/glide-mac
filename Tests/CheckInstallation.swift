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
        let entered = DispatchSemaphore(value: 0)
        let unblock = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let worker = RegistrationWorker { force in
            precondition(!Thread.isMainThread)
            if !force {
                entered.signal()
                precondition(unblock.wait(timeout: .now() + 3) == .success)
            }
            finished.signal()
        }
        worker.request(force: false)
        precondition(entered.wait(timeout: .now() + 2) == .success)
        for i in 0..<1000 { worker.request(force: i == 1) }
        precondition(finished.wait(timeout: .now()) == .timedOut)
        unblock.signal()
        for _ in 0..<2 { precondition(finished.wait(timeout: .now() + 2) == .success) }
        precondition(finished.wait(timeout: .now() + 0.1) == .timedOut)
        precondition(entered.wait(timeout: .now()) == .timedOut)

        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            checkLifecycle(bundle: bundle, defaults: defaults)
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 2) == .success)
    }

    static func checkLifecycle(bundle: Bundle, defaults: UserDefaults) {
        let app = bundle.bundleURL
        var calls = 0
        func run(_ force: Bool = false, status: OSStatus = noErr) {
            AppRegistration.perform(force: force, bundle: bundle, defaults: defaults) { url in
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
