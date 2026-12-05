import AppKit
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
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

    // The Mac's own screen: on and unlocked since when (nil while it's off, asleep or locked).
    // SAFETY: the Kindle display is never added, arranged or removed while the Mac's screen is off
    // or locked, nor in the first seconds after it comes back. On 5 Dec 2026 the Mac restarted after
    // the display was added just before the screen went to sleep and removed while it was locked.
    private var screensAsleep = false
    private var systemAsleep = false
    private var usableSince: Date?
    private let settleTime: TimeInterval = 3
    private var removalPending: String?
    private var stayAwakeID: IOPMAssertionID = 0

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
        watchMacScreen()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.kindleWatchdog() }
        refreshStatus()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Ask the Kindle to go back to its normal screen, give it a moment to hear it.
        store.releaseKindle()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        removeDisplay(reason: "quitting", evenIfScreenOff: true) // it goes when the app exits anyway
        setStayAwake(false)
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

    // MARK: - The Mac's own screen (safety)

    private func watchMacScreen() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true; self?.kindleWatchdog()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false; self?.kindleWatchdog()
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.systemAsleep = true; self?.kindleWatchdog()
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.systemAsleep = false; self?.kindleWatchdog()
        }
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            dnc.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in self?.kindleWatchdog() }
        }
    }

    /// The Mac's own screen is on, unlocked, and this user's session is the one in front.
    private var macScreenIsOn: Bool {
        if screensAsleep || systemAsleep { return false }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if (session["CGSSessionScreenIsLocked"] as? Bool) == true { return false }
        if (session[kCGSessionOnConsoleKey] as? Bool) == false { return false }
        return true
    }

    /// On and unlocked for a few seconds: safe to change displays.
    private var macScreenSettled: Bool {
        guard macScreenIsOn, let since = usableSince else { return false }
        return Date().timeIntervalSince(since) >= settleTime
    }

    private func updateMacScreenState() {
        if macScreenIsOn {
            if usableSince == nil {
                usableSince = Date()
                NSLog("KindleScreen: Mac screen on and unlocked")
            }
        } else if usableSince != nil {
            usableSince = nil
            NSLog("KindleScreen: Mac screen off or locked; Kindle display changes wait until it's back")
        }
    }

    /// Runs `work` once the Mac's screen is settled, as long as `d` is still the Kindle display.
    private func whenMacScreenSettled(for d: KindleVirtualDisplay, _ work: @escaping () -> Void) {
        guard display === d else { return }
        if macScreenSettled { work(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.whenMacScreenSettled(for: d, work) }
    }

    /// While a Kindle is showing this Mac, keep the Mac's screen from turning off (and the Mac from
    /// sleeping) when nobody touches it, as screen-sharing apps do. Released as soon as the Kindle
    /// disconnects or the app quits (macOS also drops it if the app exits). No setting is changed.
    private func setStayAwake(_ on: Bool) {
        if on && stayAwakeID == 0 {
            var id: IOPMAssertionID = 0
            let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "A Kindle is showing this Mac's screen" as CFString, &id)
            if r == kIOReturnSuccess {
                stayAwakeID = id
                NSLog("KindleScreen: keeping the Mac awake while the Kindle is connected")
            }
        } else if !on && stayAwakeID != 0 {
            IOPMAssertionRelease(stayAwakeID)
            stayAwakeID = 0
            NSLog("KindleScreen: the Mac can sleep normally again")
        }
    }

    private func kindleWatchdog() {
        loadTuningIfChanged()
        updateMacScreenState()
        setStayAwake(display != nil && kindleIsConnected)
        if captureProblem == "Needs Screen Recording permission" && CGPreflightScreenCaptureAccess() {
            captureProblem = nil
        } else if let p = captureProblem, p != "Needs Screen Recording permission",
                  Date().timeIntervalSince(problemSince) > 30 {
            captureProblem = nil // retry
        }
        // SAFETY: no display changes at all until the Mac's screen is on and unlocked.
        guard macScreenSettled else { refreshStatus(); return }
        if let reason = removalPending {
            removalPending = nil
            removeDisplay(reason: reason)
        }
        if kindleIsConnected {
            if display == nil && captureProblem == nil { addDisplay() }
        } else if display != nil {
            removeDisplay(reason: "Kindle not connected")
        }
        refreshStatus()
    }

    private func addDisplay() {
        guard macScreenSettled else { return }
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
        // the new display's sizes. Wait for that (up to ~6 s) without touching the display
        // settings, then arrange it once.
        func arrange(attempt: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                guard display === d else { return }
                if !d.isReady && attempt < 12 { arrange(attempt: attempt + 1); return }
                // Arranging changes the display setup: wait while the Mac's screen is off or locked.
                if !macScreenSettled { whenMacScreenSettled(for: d) { arrange(attempt: attempt) }; return }
                if d.isReady { d.extendBesideBuiltIn() }
                if !d.isReady || !d.setTextSize(textSize) {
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
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in whenMacScreenSettled(for: d) { d.setWhiteWallpaper() } }
                startCapture(after: 0.8)
            }
        }
        arrange(attempt: 1)
    }

    private func removeDisplay(reason: String, evenIfScreenOff: Bool = false) {
        guard display != nil else { return }
        if !evenIfScreenOff && !macScreenSettled {
            // SAFETY: not while the Mac's screen is off or locked. Stop sending pictures now;
            // the watchdog removes the display once the screen is back on and unlocked.
            if removalPending == nil {
                NSLog("KindleScreen: removing display (\(reason)) once the Mac is unlocked")
                let c = capture
                Task { await c.stop() }
            }
            removalPending = reason
            return
        }
        removalPending = nil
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
                "\(statusLine.title)\nscreen recording allowed: \(CGPreflightScreenCaptureAccess())\ndisplay: \(display != nil)\nmac screen on: \(macScreenIsOn), settled: \(macScreenSettled)\nkeeping mac awake: \(stayAwakeID != 0)\nremoval waiting: \(removalPending ?? "no")\n\(KindleVirtualDisplay.lastProblem)\n"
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
        // Near the top, so it's the obvious way to stop: the app keeps running, and tapping Start on the Kindle
        // connects again straight away. (Quit closes the app, and then nothing can connect.)
        let disconnect = NSMenuItem(title: "Disconnect Kindle", action: #selector(disconnectKindle), keyEquivalent: "d")
        disconnect.target = self
        menu.addItem(disconnect)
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
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Kindle Screen", action: #selector(quit), keyEquivalent: "q")
        quit.toolTip = "Closes this app. The Kindle can't connect until you open it again. To only disconnect the Kindle, use Disconnect Kindle."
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
        } else if kindleIsConnected && !macScreenIsOn {
            statusLine.title = "Kindle waiting: unlock the Mac"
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in removeDisplay(reason: "disconnected the Kindle") }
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
