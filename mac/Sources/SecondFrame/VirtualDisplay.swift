import CoreGraphics
import CVirtualDisplay
import Foundation

/// Creates a real extended display sized for the tablet.
final class VirtualDisplay {
    private let display: SFVirtualDisplay
    let pixelWidth: Int
    let pixelHeight: Int

    var displayID: CGDirectDisplayID { display.displayID }

    /// - Parameters:
    ///   - pixelWidth/pixelHeight: tablet panel resolution (landscape), e.g. 2560x1600.
    ///   - looksLike: HiDPI "looks like" size in points. nil = native/2 (pixel-perfect).
    init?(name: String, serial: UInt32, pixelWidth: Int, pixelHeight: Int,
          refreshRate: Double, xdpi: Double?, ydpi: Double?, looksLike: CGSize?) {
        guard SFVirtualDisplay.isSupported() else {
            Log.info("CGVirtualDisplay is not available on this macOS version")
            return nil
        }
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight

        let modes = VirtualDisplay.modes(pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                         refreshRate: refreshRate, looksLike: looksLike)
        let maxW = modes.map { $0.width }.max()! * 2
        let maxH = modes.map { $0.height }.max()! * 2

        let dpiX = xdpi ?? 274, dpiY = ydpi ?? 274
        let mm = CGSize(width: Double(pixelWidth) / dpiX * 25.4, height: Double(pixelHeight) / dpiY * 25.4)

        guard let d = SFVirtualDisplay(name: name, maxPixelsWide: UInt(maxW), maxPixelsHigh: UInt(maxH),
                                       sizeInMillimeters: mm, serialNum: serial,
                                       modes: modes, hiDPI: true) else {
            Log.info("Failed to create virtual display")
            return nil
        }
        display = d
        Log.info("Virtual display \(d.displayID) created: \(modes.first!.width)x\(modes.first!.height)pt HiDPI @\(Int(refreshRate))Hz, max \(maxW)x\(maxH)px")
    }

    /// HiDPI modes (in points). The first one is the active mode.
    private static func modes(pixelWidth: Int, pixelHeight: Int, refreshRate: Double,
                              looksLike: CGSize?) -> [SFDisplayMode] {
        let aspect = Double(pixelHeight) / Double(pixelWidth)
        func even(_ v: Double) -> Int { Int((v / 2).rounded()) * 2 }

        var sizes: [(Int, Int)] = []
        if let l = looksLike { sizes.append((even(l.width), even(l.height))) }
        // native/2 (pixel perfect), then progressively "more space" options.
        for f in [0.5, 0.5625, 0.625, 0.75, 1.0] {
            let w = even(Double(pixelWidth) * f)
            sizes.append((w, even(Double(w) * aspect)))
        }
        var seen = Set<String>()
        var result: [SFDisplayMode] = []
        let rates = refreshRate > 61 ? [refreshRate, 60] : [refreshRate]
        for (w, h) in sizes where seen.insert("\(w)x\(h)").inserted {
            for r in rates { result.append(SFDisplayMode(width: UInt(w), height: UInt(h), refreshRate: r)) }
        }
        return result
    }

    /// Global coordinates (points) of the display.
    var bounds: CGRect { CGDisplayBounds(displayID) }
}
