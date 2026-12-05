import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Keeps the latest greyscale frame (in the Kindle's own portrait orientation) and what the
/// Kindle is currently showing, and hands out the changed part as a PNG when the Kindle asks.
final class FrameStore {
    static let W = 1072
    static let H = 1448

    enum Orientation: String, CaseIterable {
        case portrait, landscapeLeft, landscapeRight
        var title: String {
            switch self {
            case .portrait: return "Portrait"
            case .landscapeLeft: return "Landscape (power button on the left)"
            case .landscapeRight: return "Landscape (power button on the right)"
            }
        }
        var isLandscape: Bool { self != .portrait }
        /// Size of the captured image for this orientation.
        var captureSize: (w: Int, h: Int) { isLandscape ? (FrameStore.H, FrameStore.W) : (FrameStore.W, FrameStore.H) }
    }

    enum Contrast: String, CaseIterable {
        case normal, high, highest
        var title: String { ["normal": "Normal", "high": "High", "highest": "Highest"][rawValue]! }
        /// black point, white point, gamma
        var curve: (Double, Double, Double) {
            switch self {
            case .normal: return (0, 255, 1.0)
            case .high: return (25, 230, 1.25)
            case .highest: return (55, 205, 1.6)
            }
        }
    }

    /// Timing knobs; can be changed at runtime (see Tuning.load()).
    struct Tuning: Codable {
        var minInterval = 0.1       // seconds between updates, at least
        var settle = 0.04           // wait for this much quiet before sending...
        var maxDelay = 0.3          // ...but never hold a change back longer than this
        var flashAfterArea = 6.0    // clean (flashing) refresh after this many screens of partial updates
        var fastMaxArea = 0.08      // updates smaller than this fraction of the screen use the fast waveform
        var cleanupDelay = 0.7      // after this much quiet, redraw fast-updated areas properly
        var fastWave = ""           // fast black/white waveform for small updates, e.g. "DU"; empty = off.
                                    // Not properly tried yet: a first test (5 Dec 2026) never reached the
                                    // Kindle (the X-Wave header wasn't sent); only its faster timing
                                    // settings were felt, and those felt worse.
        var normalWave = "GL16"     // greyscale, non-flashing

        static var file: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/KindleScreen/tuning.json")
        }
        static func load() -> Tuning? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(Tuning.self, from: data)
        }
    }

    struct Update {
        let seq: Int
        let x: Int, y: Int, w: Int, h: Int
        let flash: Bool
        let wave: String
        let png: Data
    }

    enum Reply {
        case update(Update)
        case command(String)
        case nothing
    }

    private let cond = NSCondition()
    private let W = FrameStore.W, H = FrameStore.H
    private var tuning = Tuning()
    private var orientation = Orientation.portrait
    private var rawW = FrameStore.W, rawH = FrameStore.H
    private var raw: [UInt8]        // last captured luma (capture orientation), before contrast
    private var current: [UInt8]    // Kindle orientation, after contrast/quantisation
    private var shown: [UInt8]      // what the Kindle has drawn (as far as we know)
    private var lut = [UInt8](repeating: 0, count: 256)
    private var hasFrame = false
    private var servedSeq = 0
    private var needFull = true
    private var needFlash = true
    private var partialArea = 0.0
    private var fastDirty: CGRect?  // drawn with the fast waveform, needs a proper redraw
    private var lastServe = Date.distantPast
    private var lastChange = Date.distantPast
    private var firstPending: Date?
    private var session = ""                // the receiver run we last heard from
    private var releasedSession: String?    // the run told to give the Kindle back
    private var releasedAt = Date.distantPast
    private var goneSession: String?         // said goodbye; its last request may still be open
    private(set) var lastContact: Date?

    init() {
        raw = [UInt8](repeating: 255, count: FrameStore.W * FrameStore.H)
        current = raw
        shown = raw
        setContrast(.normal)
    }

    // MARK: - Settings

    func setTuning(_ t: Tuning) { cond.lock(); tuning = t; cond.unlock() }

    func setOrientation(_ o: Orientation) {
        cond.lock()
        orientation = o
        (rawW, rawH) = o.captureSize
        raw = [UInt8](repeating: 255, count: rawW * rawH)
        current = [UInt8](repeating: 255, count: W * H)
        hasFrame = false
        needFull = true
        needFlash = true
        noteChange()
        cond.unlock()
    }

    func setContrast(_ c: Contrast) {
        let (black, white, gamma) = c.curve
        var l = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 {
            var v = (Double(i) - black) / (white - black)
            v = min(max(v, 0), 1)
            v = pow(v, gamma)
            l[i] = UInt8((v * 15).rounded() * 17) // 16 grey levels, like the e-ink panel
        }
        cond.lock()
        lut = l
        for v in 0..<rawH { convertRow(v) }
        needFull = true
        needFlash = true
        noteChange()
        cond.unlock()
    }

    func requestCleanRefresh() {
        cond.lock(); needFull = true; needFlash = true; noteChange(); cond.unlock()
    }

    /// "Disconnect Kindle": the receiver run that's connected now is told to stop at
    /// every request it makes, until it does. (A one-off message could be missed, and then the
    /// Kindle display came straight back.) A new run, started later from the Kindle, isn't affected.
    func releaseKindle() {
        cond.lock()
        releasedSession = session
        releasedAt = Date()
        lastContact = nil
        cond.broadcast()
        cond.unlock()
    }

    /// The receiver said goodbye (power button): forget it now rather than after a timeout.
    func kindleLeft(session s: String) {
        cond.lock()
        if s == session { lastContact = nil }
        goneSession = s
        cond.broadcast() // end its request that may still be waiting here
        cond.unlock()
    }

    private func isReleased(_ s: String) -> Bool {
        guard let r = releasedSession else { return false }
        if Date().timeIntervalSince(releasedAt) > 300 { releasedSession = nil; return false }
        return r == s
    }

    private func noteChange() {
        lastChange = Date()
        if firstPending == nil { firstPending = lastChange }
        cond.broadcast()
    }

    // MARK: - Capture input

    /// Writes raw row v (capture orientation) into `current` (Kindle orientation), through the LUT.
    private func convertRow(_ v: Int) {
        let W = self.W, H = self.H, rw = rawW
        raw.withUnsafeBufferPointer { r in
            current.withUnsafeMutableBufferPointer { c in
                lut.withUnsafeBufferPointer { l in
                    let src = r.baseAddress! + v * rw
                    let dst = c.baseAddress!
                    switch orientation {
                    case .portrait:
                        let d = dst + v * W
                        for u in 0..<rw { d[u] = l[Int(src[u])] }
                    case .landscapeLeft:   // Kindle turned clockwise: x = v, y = H-1-u
                        for u in 0..<rw { dst[(H - 1 - u) * W + v] = l[Int(src[u])] }
                    case .landscapeRight:  // Kindle turned anticlockwise: x = W-1-v, y = u
                        for u in 0..<rw { dst[u * W + (W - 1 - v)] = l[Int(src[u])] }
                    }
                }
            }
        }
    }

    /// Called from the capture queue with the luma plane.
    func ingest(_ base: UnsafePointer<UInt8>, bytesPerRow: Int, width: Int, height: Int) {
        cond.lock()
        defer { cond.unlock() }
        guard width == rawW, height == rawH else { return } // mid-switch; ignore
        var changed = false
        for v in 0..<rawH {
            let src = base + v * bytesPerRow
            let same = raw.withUnsafeMutableBufferPointer { r -> Bool in
                let row = r.baseAddress! + v * rawW
                if memcmp(src, row, rawW) == 0 { return true }
                memcpy(row, src, rawW)
                return false
            }
            if !same { convertRow(v); changed = true }
        }
        hasFrame = true
        if changed { noteChange() }
    }

    // MARK: - Kindle output

    /// Long-poll: returns as soon as there is something for a Kindle that has drawn update `have`.
    func next(have: Int, session s: String, timeout: TimeInterval) -> Reply {
        let deadline = Date().addingTimeInterval(timeout)
        cond.lock()
        defer { cond.unlock() }
        if isReleased(s) { return .command("quit") }
        if s == goneSession { return .nothing }
        session = s
        lastContact = Date()
        if have != servedSeq { needFull = true; needFlash = true } // (re)connected or missed an update

        while true {
            if isReleased(s) { lastContact = nil; return .command("quit") }
            if s == goneSession { return .nothing }
            let now = Date()
            let t = tuning
            if hasFrame, let rect = needFull ? CGRect(x: 0, y: 0, width: W, height: H) : changedRect() {
                let readyAt = max(lastServe.addingTimeInterval(t.minInterval),
                                  min(lastChange.addingTimeInterval(t.settle),
                                      (firstPending ?? now).addingTimeInterval(t.maxDelay)))
                if needFull || now >= readyAt {
                    return .update(makeUpdate(rect))
                }
                if now >= deadline { return .nothing }
                cond.wait(until: min(readyAt, deadline))
            } else {
                firstPending = nil
                // Nothing new: once things are quiet, redraw fast-updated areas in proper greys.
                if let dirty = fastDirty {
                    let cleanupAt = max(lastChange.addingTimeInterval(t.cleanupDelay),
                                        lastServe.addingTimeInterval(t.minInterval))
                    if now >= cleanupAt {
                        fastDirty = nil
                        return .update(makeUpdate(dirty, cleanup: true))
                    }
                    if now >= deadline { return .nothing }
                    cond.wait(until: min(cleanupAt, deadline))
                } else {
                    if now >= deadline { return .nothing }
                    cond.wait(until: deadline)
                }
            }
            if s != goneSession { lastContact = Date() }
        }
    }

    /// Bounding box of pixels that differ between `current` and `shown`.
    private func changedRect() -> CGRect? {
        var top = -1, bottom = -1, left = W, right = -1
        let W = self.W
        current.withUnsafeBufferPointer { cur in
            shown.withUnsafeBufferPointer { sh in
                for y in 0..<H {
                    let c = cur.baseAddress! + y * W, s = sh.baseAddress! + y * W
                    if memcmp(c, s, W) == 0 { continue }
                    if top < 0 { top = y }
                    bottom = y
                    var x0 = 0
                    while x0 < W && c[x0] == s[x0] { x0 += 1 }
                    var x1 = W - 1
                    while x1 > x0 && c[x1] == s[x1] { x1 -= 1 }
                    left = min(left, x0)
                    right = max(right, x1)
                }
            }
        }
        guard top >= 0 else { return nil }
        // Small margin, aligned to even pixels.
        let x0 = max(0, (left - 2) & ~1), y0 = max(0, top - 2)
        let x1 = min(W, ((right + 4) + 1) & ~1), y1 = min(H, bottom + 3)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func makeUpdate(_ r: CGRect, cleanup: Bool = false) -> Update {
        var rect = r
        let t = tuning
        let screen = Double(W * H)
        var flash = needFlash
        let area = Double(rect.width * rect.height)
        if !cleanup && (area > 0.6 * screen || partialArea + area > t.flashAfterArea * screen) {
            flash = true
        }
        if flash { rect = CGRect(x: 0, y: 0, width: W, height: H) }
        var wave = flash ? "GC16" : t.normalWave
        if !flash && !cleanup && area <= t.fastMaxArea * screen && !t.fastWave.isEmpty {
            wave = t.fastWave
            fastDirty = fastDirty.map { $0.union(rect) } ?? rect
        }
        if flash { fastDirty = nil }
        let x = Int(rect.minX), y = Int(rect.minY), w = Int(rect.width), h = Int(rect.height)

        var region = [UInt8](repeating: 0, count: w * h)
        let W = self.W
        current.withUnsafeBufferPointer { cur in
            shown.withUnsafeMutableBufferPointer { sh in
                region.withUnsafeMutableBufferPointer { reg in
                    for row in 0..<h {
                        let off = (y + row) * W + x
                        memcpy(reg.baseAddress! + row * w, cur.baseAddress! + off, w)
                        memcpy(sh.baseAddress! + off, cur.baseAddress! + off, w)
                    }
                }
            }
        }
        servedSeq += 1
        lastServe = Date()
        firstPending = nil
        needFull = false
        needFlash = false
        partialArea = flash ? 0 : partialArea + area
        return Update(seq: servedSeq, x: x, y: y, w: w, h: h, flash: flash, wave: wave,
                      png: FrameStore.png(region, w, h))
    }

    static func png(_ pixels: [UInt8], _ w: Int, _ h: Int) -> Data {
        let out = NSMutableData()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
