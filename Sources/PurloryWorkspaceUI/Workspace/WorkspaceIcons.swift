import AppKit
import SwiftUI

/// Native macOS SF Symbols iconography for workspace chrome, pouch, headers, and transient panels.
/// Consistent stroke weight and optical point sizing without custom SVG overrides.
@MainActor enum WorkspaceIcons {
    private struct CacheKey: Hashable {
        let name: String
        let sizeTenths: Int
        let weightRaw: CGFloat
    }

    private static var cache: [CacheKey: NSImage] = [:]

    static func image(
        _ symbol: String,
        size: CGFloat = 14,
        weight: NSFont.Weight = .regular
    ) -> NSImage? {
        let key = CacheKey(
            name: symbol,
            sizeTenths: Int((size * 10).rounded()),
            weightRaw: weight.rawValue
        )
        if let cached = cache[key] {
            return cached.copy() as? NSImage
        }
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
            return nil
        }
        let configuration = NSImage.SymbolConfiguration(
            pointSize: size,
            weight: weight,
            scale: .medium
        )
        let configured = base.withSymbolConfiguration(configuration) ?? base
        configured.isTemplate = true
        cache[key] = configured
        return configured.copy() as? NSImage
    }
}

struct WorkspaceIcon: View {
    let name: String
    var size: CGFloat = 14
    var weight: Font.Weight = .regular

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .imageScale(.medium)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
