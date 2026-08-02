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
        installSignalHandlers()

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

    func applicationWillTerminate(_ notification: Notification) {
        // Quit path (menu → Quit, Cmd+Q, system shutdown): stop the camera
        // so the sensor stops streaming and the LED turns off. Without this
        // the process exits while the camera is still streaming and the
        // firmware never receives the stop command (LED stays lit, sensor
        // keeps grabbing until the USB device is reset).
        stopServerIfRunning()
    }

    /// Stop the server if it's running (used by both the AppKit quit path
    /// and the SIGTERM/SIGINT handlers).
    private func stopServerIfRunning() {
        if server.running {
            server.stop()
            updateStatus()
        }
    }

    /// Retained DispatchSources for the signal handlers — a local DispatchSource
    /// is deallocated (and its handler cancelled) when it goes out of scope,
    /// which would silently disable the handler. Must be a stored property.
    private var signalSources: [DispatchSourceSignal] = []

    /// Route SIGTERM/SIGINT to a graceful stop. The default SIGTERM action
    /// kills the process immediately (bypassing applicationWillTerminate),
    /// which is exactly the LED-left-on bug — `kill`/`pkill`/logout would
    /// tear the process down without pseye_stop. A DispatchSource lets us
    /// intercept the signal on the main queue and stop cleanly.
    private func installSignalHandlers() {
        func install(_ sig: Int32) {
            signal(sig, SIG_IGN) // suppress default action; DispatchSource owns it
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                report("received signal \(sig); stopping camera")
                self?.stopServerIfRunning()
                exit(0)
            }
            source.resume()
            signalSources.append(source) // retain or the handler never fires
        }
        install(SIGTERM)
        install(SIGINT)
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
