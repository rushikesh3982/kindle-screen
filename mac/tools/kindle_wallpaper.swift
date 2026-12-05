// Sets a plain white wallpaper on the "Kindle" display only.
import AppKit
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let screen = NSScreen.screens.first(where: { $0.localizedName == "Kindle" }) else {
    print("Kindle display not found"); exit(1)
}
do {
    try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [.imageScaling: NSImageScaling.scaleAxesIndependently.rawValue])
    print("white wallpaper set on the Kindle display only")
} catch { print("failed:", error.localizedDescription); exit(1) }
