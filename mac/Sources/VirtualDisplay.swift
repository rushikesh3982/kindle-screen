import CoreGraphics
import Foundation

/// The "Kindle" display that macOS sees. It exists as long as this object lives.
final class KindleVirtualDisplay {
    /// Text-size choices: logical size in points (rendered at 2x, then scaled to the Kindle's 1072x1448).
    enum TextSize: String, CaseIterable {
        case large, medium, small
        /// Portrait size in points; landscape swaps width and height.
        var points: (w: Int, h: Int) {
            switch self {
            case .large: return (640, 864)
            case .medium: return (720, 972)
            case .small: return (804, 1086)
            }
        }
        func points(landscape: Bool) -> (w: Int, h: Int) {
            landscape ? (points.h, points.w) : points
        }
        var title: String {
            switch self {
            case .large: return "Large Text"
            case .medium: return "Medium Text"
            case .small: return "Small Text (more space)"
            }
        }
    }

    private let display: CGVirtualDisplay
    let landscape: Bool
    var displayID: CGDirectDisplayID { display.displayID }

    /// macOS only allows desktop modes that match the display's physical shape, so portrait
    /// and landscape are two different virtual displays (different serial numbers, so macOS
    /// remembers arrangement and wallpaper separately for each).
    /// `generation` changes the display's identity (its serial number). macOS remembers settings
    /// per identity, and once (5 Dec 2026) it remembered something that stopped the landscape
    /// display from ever switching on again; a fresh identity fixed it.
    private static let callbackQueue = DispatchQueue(label: "kindlescreen.virtual-display")

    /// macOS offers the display's sizes once it has fully set the display up.
    var isReady: Bool {
        !((CGDisplayCopyAllDisplayModes(displayID, nil) as? [CGDisplayMode]) ?? []).isEmpty
    }

    init?(landscape: Bool, generation: Int = 0) {
        self.landscape = landscape
        let desc = CGVirtualDisplayDescriptor()
        // Not the main queue: the app changes display settings on the main thread and macOS
        // waits for this display's own callbacks meanwhile; on one thread that stalled the app.
        desc.queue = KindleVirtualDisplay.callbackQueue
        desc.name = "Kindle"
        desc.maxPixelsWide = 2172 // room for portrait and landscape modes at 2x
        desc.maxPixelsHigh = 2172
        desc.sizeInMillimeters = landscape ? CGSize(width: 122.6, height: 90.8) : CGSize(width: 90.8, height: 122.6) // 6" at 300 ppi
        desc.productID = 0x4B53
        desc.vendorID = 0x3A11
        desc.serialNum = UInt32((landscape ? 0x0003 : 0x0001) + 0x100 * generation)
        desc.terminationHandler = { _, _ in NSLog("KindleScreen: virtual display terminated") }
        guard let d = CGVirtualDisplay(descriptor: desc) else { return nil }
        display = d

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = TextSize.allCases.map {
            let p = $0.points(landscape: landscape)
            return CGVirtualDisplayMode(width: UInt32(p.w), height: UInt32(p.h), refreshRate: 60)
        }
        guard d.apply(settings) else { return nil }
    }

    /// Make it a separate screen (not a mirror), to the right of the built-in display.
    func extendBesideBuiltIn() {
        let id = displayID
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        let others = ids.prefix(Int(n)).filter { $0 != id }
        let builtin = others.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? others.first ?? CGMainDisplayID()

        // Every change makes macOS rearrange all screens, which is slow: only change what's needed.
        var cfg: CGDisplayConfigRef?
        if CGDisplayIsInMirrorSet(id) != 0 || others.contains(where: { CGDisplayIsInMirrorSet($0) != 0 }) {
            CGBeginDisplayConfiguration(&cfg)
            CGConfigureDisplayMirrorOfDisplay(cfg, id, kCGNullDirectDisplay)
            for other in others { CGConfigureDisplayMirrorOfDisplay(cfg, other, kCGNullDirectDisplay) }
            CGCompleteDisplayConfiguration(cfg, .forSession)
        }

        // Place it to the right of everything else, top-aligned with the built-in display.
        let rightEdge = others.map { CGDisplayBounds($0).maxX }.max() ?? CGDisplayBounds(builtin).maxX
        let origin = CGDisplayBounds(id).origin
        if origin.x != rightEdge || origin.y != CGDisplayBounds(builtin).minY {
            CGBeginDisplayConfiguration(&cfg)
            CGConfigureDisplayOrigin(cfg, id, Int32(rightEdge), Int32(CGDisplayBounds(builtin).minY))
            CGCompleteDisplayConfiguration(cfg, .forSession)
        }
    }

    /// Why the last setTextSize failed (shown by the app's /status, for troubleshooting).
    static var lastProblem = ""

    @discardableResult
    func setTextSize(_ size: TextSize) -> Bool {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode]) ?? []
        let p = size.points(landscape: landscape)
        guard let mode = modes.first(where: { $0.width == p.w && $0.height == p.h && $0.pixelWidth == p.w * 2 }),
              mode.isUsableForDesktopGUI() else {
            KindleVirtualDisplay.lastProblem = "wanted \(p.w)x\(p.h) pts; display \(displayID) offers: " + modes.map {
                "\($0.width)x\($0.height)/\($0.pixelWidth)x\($0.pixelHeight)\($0.isUsableForDesktopGUI() ? "" : "(unusable)")"
            }.joined(separator: " ")
            NSLog("KindleScreen: \(KindleVirtualDisplay.lastProblem)")
            return false
        }
        if let now = CGDisplayCopyDisplayMode(displayID), now.width == mode.width, now.height == mode.height,
           now.pixelWidth == mode.pixelWidth {
            return true // already set: don't make macOS rearrange the screens
        }
        var cfg: CGDisplayConfigRef?
        CGBeginDisplayConfiguration(&cfg)
        CGConfigureDisplayWithDisplayMode(cfg, displayID, mode, nil)
        return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
    }
}

import AppKit

extension KindleVirtualDisplay {
    /// Plain white wallpaper on this display only: busy wallpapers look muddy and ghost on e-ink.
    func setWhiteWallpaper() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/KindleScreen")
        let file = dir.appendingPathComponent("white.png")
        if !FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FrameStore.png([UInt8](repeating: 255, count: 64 * 64), 64, 64).write(to: file)
        }
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }) else { return }
        if NSWorkspace.shared.desktopImageURL(for: screen) == file { return }
        try? NSWorkspace.shared.setDesktopImageURL(file, for: screen,
                                                   options: [.imageScaling: NSImageScaling.scaleAxesIndependently.rawValue])
    }
}
