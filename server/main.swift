//
//  main.swift — menu-bar app hosting the PS3 Eye MJPEG server.
//  No signing/entitlements needed (ad-hoc is fine).
//
import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let server = PSEyeServer()
    private var modeItems: [NSMenuItem] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // CRITICAL: this is an LSUIElement (menu-bar-only) app, so AppKit
        // considers it idle and eligible for Automatic Termination — macOS
        // SIGTERMs it mid-stream (killed the server while VLC was connected).
        // Disable it explicitly.
        ProcessInfo.processInfo.disableAutomaticTermination("PS3 Eye is streaming")

        // Load prefs
        if let raw = UserDefaults.standard.object(forKey: "mode") as? Int,
           let m = PSEyeMode(rawValue: raw) {
            server.mode = m
        }
        let port = UserDefaults.standard.integer(forKey: "port")
        if port > 0 && port < 65536 {
            server.port = UInt16(port)
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.title = "🅿️"
            button.toolTip = "PS3 Eye Camera"
        }

        let menu = NSMenu()
        let title = NSMenuItem(title: "PS3 Eye Camera", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)

        let statusLabel = NSMenuItem(title: "—", action: nil, keyEquivalent: "")
        statusLabel.tag = 100
        statusLabel.isEnabled = false
        menu.addItem(statusLabel)
        menu.addItem(.separator())

        // Mode submenu
        let modeMenu = NSMenu()
        for m in PSEyeMode.menuOrder {
            let item = NSMenuItem(title: m.label, action: #selector(changeMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = m
            item.state = (m == server.mode) ? .on : .off
            modeMenu.addItem(item)
            modeItems.append(item)
        }
        let modeItem = NSMenuItem(title: "Capture mode", action: nil, keyEquivalent: "")
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        let startItem = NSMenuItem(title: "Start Server", action: #selector(toggleServer), keyEquivalent: "s")
        startItem.tag = 101
        startItem.target = self
        menu.addItem(startItem)

        let openItem = NSMenuItem(title: "Open in Browser", action: #selector(openBrowser), keyEquivalent: "o")
        openItem.tag = 102
        openItem.target = self
        openItem.isEnabled = false
        menu.addItem(openItem)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        statusItem?.menu = menu
        updateStatus()

        // Auto-start
        _ = server.start()
        updateStatus()
    }

    @objc func changeMode(_ sender: NSMenuItem) {
        guard let m = sender.representedObject as? PSEyeMode else { return }
        server.mode = m
        UserDefaults.standard.set(m.rawValue, forKey: "mode")
        for item in modeItems {
            item.state = (item.representedObject as? PSEyeMode == m) ? .on : .off
        }
        // Restart capture with the new mode — the HTTP listener stays up,
        // so the web page never loses connectivity (the page auto-rearms
        // its <img> when it sees the epoch bump in /status.json).
        if server.running {
            _ = server.restart()
        }
        updateStatus()
    }

    @objc func toggleServer() {
        if server.running {
            server.stop()
        } else {
            _ = server.start()
        }
        updateStatus()
    }

    @objc func openBrowser() {
        NSWorkspace.shared.open(server.streamURL)
    }

    private func updateStatus() {
        guard let menu = statusItem?.menu else { return }
        let statusLabel = menu.item(withTag: 100)
        let startItem = menu.item(withTag: 101)
        let openItem = menu.item(withTag: 102)

        if server.running {
            statusLabel?.title = "Serving \(server.mode.label) at http://localhost:\(server.port)/stream"
            startItem?.title = "Stop Server"
            openItem?.isEnabled = true
            statusItem?.button?.toolTip = statusLabel?.title
        } else {
            statusLabel?.title = "Camera not found — plug in the PS3 Eye"
            startItem?.title = "Start Server"
            openItem?.isEnabled = false
            statusItem?.button?.toolTip = "PS3 Eye Camera (offline)"
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
