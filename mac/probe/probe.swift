// Probe: create the Kindle virtual display for a few seconds and list the
// display modes macOS offers for it (points vs pixels), then exit.
import Foundation
import CoreGraphics

let desc = CGVirtualDisplayDescriptor()
desc.queue = DispatchQueue.main
desc.name = "Kindle (probe)"
desc.maxPixelsWide = 1608
desc.maxPixelsHigh = 2172
desc.sizeInMillimeters = CGSize(width: 90.8, height: 122.6)
desc.productID = 0x4B53
desc.vendorID = 0x3A11
desc.serialNum = 0x0001

guard let display = CGVirtualDisplay(descriptor: desc) else {
    print("FAILED to create virtual display"); exit(1)
}
let settings = CGVirtualDisplaySettings()
settings.hiDPI = 1
settings.modes = [(640, 864), (720, 972), (804, 1086)].map {
    CGVirtualDisplayMode(width: UInt32($0.0), height: UInt32($0.1), refreshRate: 60)
}
print("applySettings:", display.apply(settings))
let id = display.displayID
print("displayID:", id)

DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
    let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
    for m in modes {
        print(String(format: "mode %4dx%-4d points  %4dx%-4d pixels  usable=%d", m.width, m.height, m.pixelWidth, m.pixelHeight, m.isUsableForDesktopGUI() ? 1 : 0))
    }
    if let cur = CGDisplayCopyDisplayMode(id) {
        print(String(format: "CURRENT  %dx%d points  %dx%d pixels", cur.width, cur.height, cur.pixelWidth, cur.pixelHeight))
    }
    // Extend (not mirror), place right of the built-in display, pick 640x864 HiDPI.
    var builtin: CGDirectDisplayID = 0
    do { var ids = [CGDirectDisplayID](repeating: 0, count: 8); var n: UInt32 = 0
         CGGetOnlineDisplayList(8, &ids, &n)
         builtin = ids.prefix(Int(n)).first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? 0 }
    var cfg: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&cfg)
    print("unmirror virtual rc:", CGConfigureDisplayMirrorOfDisplay(cfg, id, kCGNullDirectDisplay).rawValue)
    print("unmirror builtin rc:", CGConfigureDisplayMirrorOfDisplay(cfg, builtin, kCGNullDirectDisplay).rawValue)
    print("complete unmirror rc:", CGCompleteDisplayConfiguration(cfg, .forSession).rawValue)
    usleep(500_000)
    let bw = Int32(CGDisplayPixelsWide(builtin))
    CGBeginDisplayConfiguration(&cfg)
    CGConfigureDisplayOrigin(cfg, builtin, 0, 0)
    CGConfigureDisplayOrigin(cfg, id, bw, 0)
    if let m = modes.first(where: { $0.width == 640 && $0.pixelWidth == 1280 }) {
        CGConfigureDisplayWithDisplayMode(cfg, id, m, nil)
    }
    print("complete layout rc:", CGCompleteDisplayConfiguration(cfg, .forSession).rawValue)
    usleep(500_000)
    if let cur = CGDisplayCopyDisplayMode(id) {
        print(String(format: "NOW  %dx%d points  %dx%d pixels", cur.width, cur.height, cur.pixelWidth, cur.pixelHeight))
    }
    print("main display:", CGMainDisplayID(), "virtual:", id, "mirrorOf:", CGDisplayMirrorsDisplay(id), "isInMirrorSet:", CGDisplayIsInMirrorSet(id))
    var ids = [CGDirectDisplayID](repeating: 0, count: 8); var n: UInt32 = 0
    CGGetOnlineDisplayList(8, &ids, &n)
    for d in ids.prefix(Int(n)) { print("display", d, "bounds", CGDisplayBounds(d), "builtin", CGDisplayIsBuiltin(d)) }
    let b = CGDisplayBounds(id)
    print("bounds:", b, "online displays:", { var n: UInt32 = 0; CGGetOnlineDisplayList(0, nil, &n); return n }())
    exit(0)
}
dispatchMain()
