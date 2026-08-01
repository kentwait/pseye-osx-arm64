//
//  PSEyeApp.swift — container app for the PS3 Eye camera system extension.
//  Installs/activates the extension via OSSystemExtensionRequest, shows the
//  approval status, and offers a menu-bar status item.
//
import SwiftUI
import SystemExtensions

@main
struct PSEyeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var installer: ExtensionInstaller!

    func applicationDidFinishLaunching(_ notification: Notification) {
        installer = ExtensionInstaller()
        installer.install()

        // Menu bar status item
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.title = "🅿️"
            button.toolTip = "PS3 Eye Driver"
        }
        let menu = NSMenu()
        let statusLabel = NSMenuItem(title: "PS3 Eye Driver", action: nil, keyEquivalent: "")
        statusLabel.isEnabled = false
        menu.addItem(statusLabel)
        menu.addItem(NSMenuItem(title: "Reinstall Extension", action: #selector(reinstall), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))
        statusItem?.menu = menu

        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func reinstall() {
        installer?.install()
    }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

final class ExtensionInstaller: NSObject, OSSystemExtensionRequestDelegate {
    private let extensionBundleID = "io.github.kentwait.pseye.extension"

    func install() {
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: extensionBundleID, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        showAlert("Approval required",
                  "Please approve the PS3 Eye driver in System Settings → Privacy & Security.")
    }

    func request(_ request: OSSystemExtensionRequest,
                 didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed:
            showAlert("PS3 Eye Driver", "The PS3 Eye camera driver is now active.")
        case .willCompleteAfterReboot:
            showAlert("PS3 Eye Driver", "The driver will become active after you restart your Mac.")
        @unknown default:
            break
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        showAlert("PS3 Eye Driver failed", error.localizedDescription)
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
