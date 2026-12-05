import AppKit
import CoreGraphics
import Foundation
import ServiceManagement

let kServerPort: UInt16 = 8766

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Allow Screen Recording…", action: #selector(openPermissionSettings), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleStartAtLogin), keyEquivalent: "")
    private var textSizeItems: [NSMenuItem] = []
    private var contrastItems: [NSMenuItem] = []

    private var display: KindleVirtualDisplay?
    private let store = FrameStore()
    private let capture = DisplayCapture()
    private var server: HTTPServer?
    private var token = ""
    private var captureProblem: String? {
        didSet { if captureProblem != oldValue { problemSince = Date() } }
    }
    private var problemSince = Date()
    private var timer: Timer?

    private let defaults = UserDefaults.standard
    private var freshIdentityTries = 0
    private var textSize: KindleVirtualDisplay.TextSize {
        get { KindleVirtualDisplay.TextSize(rawValue: defaults.string(forKey: "textSize") ?? "") ?? .large }
        set { defaults.set(newValue.rawValue, forKey: "textSize") }
    }
    private var orientation: FrameStore.Orientation {
        get { FrameStore.Orientation(rawValue: defaults.string(forKey: "orientation") ?? "") ?? .portrait }
        set { defaults.set(newValue.rawValue, forKey: "orientation") }
    }
    private var orientationItems: [NSMenuItem] = []
    private var tuningStamp: Date?
    private var contrast: FrameStore.Contrast {
        get { FrameStore.Contrast(rawValue: defaults.string(forKey: "contrast") ?? "") ?? .high }
        set { defaults.set(newValue.rawValue, forKey: "contrast") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.portrait", accessibilityDescription: "Kindle Screen")
        buildMenu()

        // Start at login (once, by default). The user can switch it off in the menu
        // or in System Settings → General → Login Items.
        if !defaults.bool(forKey: "loginItemConfigured") {
            do { try SMAppService.mainApp.register() } catch { NSLog("KindleScreen: login item: \(error)") }
            defaults.set(true, forKey: "loginItemConfigured")
        }

        token = loadToken()
        store.setOrientation(orientation)
        store.setContrast(contrast)
        loadTuningIfChanged()

        // SAFETY: the Kindle display is only created while a Kindle is actually connected
        // and showing it (see kindleWatchdog). It is never created without Screen Recording
        // permission, so no window or system prompt can end up on a screen nobody can see.
        if !CGPreflightScreenCaptureAccess() {
            captureProblem = "Needs Screen Recording permission"
        }

        do {
            server = try HTTPServer(port: kServerPort) { [weak self] req in
                self?.handle(req) ?? HTTPServer.Response(status: 404)
            }
        } catch {
            statusLine.title = "Network error: \(error.localizedDescription)"
        }

        capture.onFrame = { [weak self] base, bpr, w, h in self?.store.ingest(base, bytesPerRow: bpr, width: w, height: h) }
        capture.onStop = { [weak self] _ in
            // Capture died (e.g. permission revoked): don't leave a display nobody can see.
            DispatchQueue.main.async { self?.removeDisplay(reason: "capture stopped") }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.kindleWatchdog() }
        refreshStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Ask the Kindle to go back to its normal screen, give it a moment to hear it.
        store.releaseKindle()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        removeDisplay(reason: "quitting")
        server?.stop()
    }

    // MARK: - Display lifecycle (safety)

    /// Seconds without any request from the Kindle before the display is removed.
    private let kindleGoneAfter: TimeInterval = 25

    private var kindleIsConnected: Bool {
        guard let seen = store.lastContact else { return false }
        return Date().timeIntervalSince(seen) < kindleGoneAfter
    }

    /// Speed settings live in tuning.json so they can be adjusted without rebuilding the app.
    private func loadTuningIfChanged() {
        let file = FrameStore.Tuning.file
        let stamp = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if !FileManager.default.fileExists(atPath: file.path) {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? enc.encode(FrameStore.Tuning()).write(to: file)
            return
        }
        guard stamp != tuningStamp else { return }
        tuningStamp = stamp
        if let t = FrameStore.Tuning.load() {
            store.setTuning(t)
            NSLog("KindleScreen: tuning loaded")
        }
    }

    private func kindleWatchdog() {
        loadTuningIfChanged()
        if captureProblem == "Needs Screen Recording permission" && CGPreflightScreenCaptureAccess() {
            captureProblem = nil
        } else if let p = captureProblem, p != "Needs Screen Recording permission",
                  Date().timeIntervalSince(problemSince) > 30 {
            captureProblem = nil // retry
        }
        if kindleIsConnected {
            if display == nil && captureProblem == nil { addDisplay() }
        } else if display != nil {
            removeDisplay(reason: "Kindle not connected")
        }
        refreshStatus()
    }

    private func addDisplay() {
        guard CGPreflightScreenCaptureAccess() else {
            captureProblem = "Needs Screen Recording permission"
            return
        }
        guard let d = KindleVirtualDisplay(landscape: orientation.isLandscape,
                                           generation: defaults.integer(forKey: "displayGeneration")) else {
            captureProblem = "Could not create the Kindle display"
            return
        }
        display = d
        NSLog("KindleScreen: display added")
        // macOS needs a moment (usually under a second, sometimes several) before it offers
        // the new display's sizes. Keep trying for up to ~6 s.
        func arrange(attempt: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 1 ? 1.0 : 0.5)) { [self] in
                guard display === d else { return }
                d.extendBesideBuiltIn()
                if !d.setTextSize(textSize) {
                    if attempt < 11 { arrange(attempt: attempt + 1); return }
                    removeDisplay(reason: "mode not available")
                    // macOS never switched the display on. Try up to twice with a fresh identity
                    // (see KindleVirtualDisplay.init); the watchdog adds it again within a second.
                    if freshIdentityTries < 2 {
                        freshIdentityTries += 1
                        defaults.set(defaults.integer(forKey: "displayGeneration") + 1, forKey: "displayGeneration")
                        NSLog("KindleScreen: display never came up; trying a fresh identity")
                        return
                    }
                    captureProblem = "Couldn't set the Kindle display size"
                    return
                }
                freshIdentityTries = 0
                if attempt > 1 { NSLog("KindleScreen: display ready after \(attempt) tries") }
                KindleVirtualDisplay.lastProblem = "display ready after \(attempt) tries"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { d.setWhiteWallpaper() }
                startCapture(after: 0.8)
            }
        }
        arrange(attempt: 1)
    }

    private func removeDisplay(reason: String) {
        guard display != nil else { return }
        NSLog("KindleScreen: removing display (\(reason))")
        let c = capture
        Task { await c.stop() }
        display = nil // releasing it removes the display; macOS moves its windows back
        refreshStatus()
    }

    // MARK: - Kindle requests

    private func handle(_ req: HTTPServer.Request) -> HTTPServer.Response {
        guard req.query["t"] == token else { return .init(status: 403) }
        switch req.path {
        case "/frame":
            let have = Int(req.query["have"] ?? "") ?? -1
            switch store.next(have: have, session: req.query["s"] ?? "", timeout: 20) {
            case .update(let u):
                return .init(status: 200, headers: [
                    "X-Seq": "\(u.seq)", "X-X": "\(u.x)", "X-Y": "\(u.y)",
                    "X-W": "\(u.w)", "X-H": "\(u.h)", "X-Flash": u.flash ? "1" : "0", "X-Wave": u.wave,
                    "Content-Type": "image/png",
                ], body: u.png)
            case .command(let c):
                return .init(status: 204, headers: ["X-Cmd": c])
            case .nothing:
                return .init(status: 204)
            }
        case "/bye":
            store.kindleLeft(session: req.query["s"] ?? "")
            DispatchQueue.main.async { [self] in kindleWatchdog() } // remove the display now
            return .init(status: 204)
        case "/status": // for troubleshooting: what the menu's status line says
            let text = DispatchQueue.main.sync { [self] in
                "\(statusLine.title)\nscreen recording allowed: \(CGPreflightScreenCaptureAccess())\ndisplay: \(display != nil)\n\(KindleVirtualDisplay.lastProblem)\n"
            }
            return .init(status: 200, body: Data(text.utf8))
        case "/ping":
            return .init(status: 200, body: Data("ok".utf8))
        default:
            return .init(status: 404)
        }
    }

    // MARK: - Capture

    private func startCapture(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            guard let id = display?.displayID else { return }
            if !CGPreflightScreenCaptureAccess() {
                captureProblem = "Needs Screen Recording permission"
                removeDisplay(reason: "no permission")
                return
            }
            Task {
                do {
                    let size = self.orientation.captureSize
                    try await capture.start(displayID: id, width: size.w, height: size.h, fps: 20)
                    await MainActor.run { self.captureProblem = nil; self.store.requestCleanRefresh(); self.refreshStatus() }
                } catch {
                    await MainActor.run {
                        self.captureProblem = "Capture error: \(error.localizedDescription)"
                        self.removeDisplay(reason: "capture failed")
                    }
                }
            }
        }
    }

    // MARK: - Menu

    private func buildMenu() {
        let menu = NSMenu()
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        permissionItem.target = self
        permissionItem.isHidden = true
        menu.addItem(permissionItem)
        menu.addItem(.separator())

        let clean = NSMenuItem(title: "Clean Refresh", action: #selector(cleanRefresh), keyEquivalent: "r")
        clean.target = self
        menu.addItem(clean)

        let orientationMenu = NSMenu()
        for o in FrameStore.Orientation.allCases {
            let item = NSMenuItem(title: o.title, action: #selector(pickOrientation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = o.rawValue
            orientationMenu.addItem(item)
            orientationItems.append(item)
        }
        let orientationItem = NSMenuItem(title: "Orientation", action: nil, keyEquivalent: "")
        orientationItem.submenu = orientationMenu
        menu.addItem(orientationItem)

        let sizeMenu = NSMenu()
        for size in KindleVirtualDisplay.TextSize.allCases {
            let item = NSMenuItem(title: size.title, action: #selector(pickTextSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = size.rawValue
            sizeMenu.addItem(item)
            textSizeItems.append(item)
        }
        let sizeItem = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        sizeItem.submenu = sizeMenu
        menu.addItem(sizeItem)

        let contrastMenu = NSMenu()
        for c in FrameStore.Contrast.allCases {
            let item = NSMenuItem(title: c.title, action: #selector(pickContrast(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = c.rawValue
            contrastMenu.addItem(item)
            contrastItems.append(item)
        }
        let contrastItem = NSMenuItem(title: "Contrast", action: nil, keyEquivalent: "")
        contrastItem.submenu = contrastMenu
        menu.addItem(contrastItem)

        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        let disconnect = NSMenuItem(title: "Return Kindle to Normal", action: #selector(disconnectKindle), keyEquivalent: "")
        disconnect.target = self
        menu.addItem(disconnect)
        let quit = NSMenuItem(title: "Quit Kindle Screen", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
    }

    private func refreshStatus() {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        for item in orientationItems { item.state = (item.representedObject as? String) == orientation.rawValue ? .on : .off }
        for item in textSizeItems { item.state = (item.representedObject as? String) == textSize.rawValue ? .on : .off }
        for item in contrastItems { item.state = (item.representedObject as? String) == contrast.rawValue ? .on : .off }
        permissionItem.isHidden = captureProblem != "Needs Screen Recording permission"
        if let p = captureProblem {
            statusLine.title = p
        } else if let seen = store.lastContact, Date().timeIntervalSince(seen) < 30 {
            statusLine.title = "Kindle connected"
        } else {
            statusLine.title = "Waiting for Kindle…"
        }
    }

    @objc private func cleanRefresh() { store.requestCleanRefresh() }

    @objc private func toggleStartAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch { NSLog("KindleScreen: login item: \(error)") }
        refreshStatus()
    }

    @objc private func pickTextSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let size = KindleVirtualDisplay.TextSize(rawValue: raw) else { return }
        textSize = size
        display?.setTextSize(size)
        startCapture(after: 0.8) // the display changed size; restart capture
        refreshStatus()
    }

    @objc private func pickOrientation(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let o = FrameStore.Orientation(rawValue: raw) else { return }
        let shapeChanged = o.isLandscape != orientation.isLandscape
        orientation = o
        store.setOrientation(o)
        if shapeChanged {
            // Portrait and landscape are different displays: remove this one; the watchdog
            // adds the other one straight away (the Kindle is still connected).
            removeDisplay(reason: "orientation change")
        } else {
            startCapture(after: 0.3) // same display, just rotated the other way
        }
        refreshStatus()
    }

    @objc private func pickContrast(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let c = FrameStore.Contrast(rawValue: raw) else { return }
        contrast = c
        store.setContrast(c)
        refreshStatus()
    }

    @objc private func disconnectKindle() {
        store.releaseKindle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in removeDisplay(reason: "returned Kindle to normal") }
    }

    @objc private func openPermissionSettings() {
        // No Kindle display exists at this point, so the prompt and Settings open on the main screen.
        removeDisplay(reason: "asking for permission")
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Token

    private func loadToken() -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/KindleScreen")
        let file = dir.appendingPathComponent("token")
        if let t = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        try? t.write(to: file, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return t
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
