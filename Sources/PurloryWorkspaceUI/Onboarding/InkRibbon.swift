import SwiftUI

/// Evaluate the on-boarding WebGL fragment once per 4.5 pt cell. The shader's
/// coordinate origin is bottom-left, so only invert the rows at image upload.
struct InkRibbon: View {
    let dark: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var start = Date()
    private static let day: [UInt32] = [0xF8F9_FCFF, 0xE6EC_F5FF, 0xBDD0_E8FF, 0x6E95_C2FF, 0x305C_84FF]
    private static let night: [UInt32] = [0x1114_16FF, 0x1822_32FF, 0x284A_73FF, 0x5686_BFFF, 0xB6D4_F6FF]

    static func frameTime(elapsed: Double, reduced: Bool) -> Double {
        reduced ? 3.4 : elapsed
    }

    static func indices(width: Double, height: Double, time: Double) -> [UInt8] {
        guard width > 0, height > 0 else { return [] }
        let cols = Int(ceil(width / 4.5)), rows = Int(ceil(height / 4.5))
        let phase = time * 0.35
        func smooth(_ x: Double) -> Double {
            let v = max(0, min(1, x))
            return v * v * (3 - 2 * v)
        }
        func bayer(_ x: Int, _ y: Int) -> Int {
            (2 * (x & 1) + 3 * (y & 1)) & 3
        }
        var pixels = [UInt8](repeating: 0, count: cols * rows)
        for x in 0 ..< cols {
            let u = (Double(x) + 0.5) * 4.5 / width
            let center = 0.165 + 0.068 * sin(u * 3.9 + phase) + 0.022 * sin(u * 9.8 - phase * 1.35)
            let dx = (u - 0.5) * 1.15
            for y in 0 ..< min(rows, Int(ceil((center + 0.175) * height / 4.5))) {
                let v = (Double(y) + 0.5) * 4.5 / height
                let r = (v - center + 0.175) / 0.35
                let profile = smooth(r / 0.36) * (1 - smooth((r - 0.64) / 0.36))
                let dy = (v - 0.54) * 1.72
                let safe = smooth((sqrt(dx * dx + dy * dy) - 0.24) / 0.32)
                let level = 4 * min(0.999, max(0, profile * (0.35 + 0.65 * r) * safe))
                let threshold = bayer(x, y) * 16 + bayer(x >> 1, y >> 1) * 4 + bayer(x >> 2, y >> 2)
                let base = Int(level)
                pixels[y * cols + x] = UInt8(base + (level - Double(base) > Double(threshold) / 64 ? 1 : 0))
            }
        }
        return pixels
    }

    var body: some View {
        TimelineView(.animation(paused: reduced || phase != .active)) { clock in
            let seconds = Self.frameTime(elapsed: clock.date.timeIntervalSince(start), reduced: reduced)
            Canvas(opaque: true, rendersAsynchronously: true) { context, size in
                let width = Int(ceil(size.width / 4.5)), height = Int(ceil(size.height / 4.5))
                guard width > 0, height > 0 else { return }
                let palette = (dark ? Self.night : Self.day).map(\.bigEndian)
                let cells = Self.indices(width: size.width, height: size.height, time: seconds)
                var pixels = [UInt32](repeating: palette[0], count: cells.count)
                for y in 0 ..< height {
                    for x in 0 ..< width {
                        pixels[(height - 1 - y) * width + x] = palette[Int(cells[y * width + x])]
                    }
                }
                let bytes = pixels.withUnsafeBytes { Data($0) }
                guard let provider = CGDataProvider(data: bytes as CFData),
                      let image = CGImage(
                          width: width,
                          height: height,
                          bitsPerComponent: 8,
                          bitsPerPixel: 32,
                          bytesPerRow: width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                          provider: provider,
                          decode: nil,
                          shouldInterpolate: false,
                          intent: .defaultIntent
                      ) else { return }
                let rect = CGRect(
                    x: 0,
                    y: size.height - Double(height) * 4.5,
                    width: Double(width) * 4.5,
                    height: Double(height) * 4.5
                )
                context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: rect)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
