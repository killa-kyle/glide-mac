import CoreServices
import Foundation

// Launch Services can block on volume metadata indefinitely. Never wait for
// this worker, even from Accessibility setup. OR coalesces requests while busy
// and preserves a forced refresh without accumulating jobs or threads.
final class RegistrationWorker: @unchecked Sendable {
    private let requests: DispatchSourceUserDataOr

    init(perform: @escaping @Sendable (Bool) -> Void) {
        let queue = DispatchQueue(label: "Glide.registration", qos: .utility)
        requests = DispatchSource.makeUserDataOrSource(queue: queue)
        requests.setEventHandler { [weak self] in
            guard let self else { return }
            perform(self.requests.data & 2 != 0)
        }
        requests.activate()
    }

    func request(force: Bool) {
        requests.or(data: force ? 2 : 1)
    }
}

enum AppRegistration {
    private static let worker = RegistrationWorker { force in
        perform(force: force, bundle: .main, defaults: .standard) { LSRegisterURL($0 as CFURL, true) }
    }

    static func refresh(force: Bool = false) {
        worker.request(force: force)
    }

    // Register this copy only. Never reset privacy grants or remove other installations.
    static func perform(force: Bool, bundle: Bundle, defaults: UserDefaults,
                        register: (URL) -> OSStatus) {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let url = bundle.bundleURL
        guard url.pathExtension == "app",
              !url.pathComponents.contains("AppTranslocation"),
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return }

        let key = "Glide.registeredInstallation"
        let identity = [url.path, version, build]
        guard force || defaults.stringArray(forKey: key) != identity else { return }
        let status = register(url)
        if status == noErr {
            defaults.set(identity, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
            NSLog("Glide registration failed (%d). Will retry on next launch.", status)
        }
    }
}
