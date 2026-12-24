import SwiftUI
import Sparkle

@MainActor
final class GlideUpdateDriver: SPUStandardUserDriver {
    var isBusy: () -> Bool = { false }

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        super.dismissUpdateInstallation()
        let alert = NSAlert()
        guard appcastItem.signingValidationStatus == .succeeded else {
            alert.messageText = "Glide couldn’t verify the update feed"
            alert.informativeText = "Your installation is unchanged. Try again later."
            alert.runModal()
            reply(.dismiss)
            return
        }
        alert.messageText = "Glide \(appcastItem.displayVersionString) is available"
        alert.informativeText = "Glide will download and verify the update, then restart automatically."
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        reply(alert.runModal() == .alertFirstButtonReturn ? .install : .dismiss)
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if isBusy() {
            super.showReady(toInstallAndRelaunch: reply)
        } else {
            reply(.install)
        }
    }
}

@MainActor
final class GlideUpdates {
    static let shared = GlideUpdates()
    private let driver = GlideUpdateDriver(hostBundle: .main, delegate: nil)
    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                          userDriver: driver, delegate: nil)
    private var started = false

    func check(agent: TaskSession) {
        driver.isBusy = { [weak agent] in agent?.active == true || agent?.busy == true }
        do {
            if !started {
                try updater.start()
                started = true
            }
            updater.checkForUpdates()
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

struct UpdateCommand: Commands {
    @ObservedObject var agent: TaskSession

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { GlideUpdates.shared.check(agent: agent) }
                .disabled(agent.active || agent.busy)
        }
    }
}
