import CoreServices
import Foundation

enum AppRegistration {
    // Register this copy only. Never reset privacy grants or remove other installations.
    static func refresh(force: Bool = false, bundle: Bundle = .main,
                        defaults: UserDefaults = .standard,
                        register: (URL) -> OSStatus = { LSRegisterURL($0 as CFURL, true) }) {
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
