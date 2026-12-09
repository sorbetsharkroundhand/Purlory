import AppKit
import SwiftUI

/// Native macOS SF Symbols iconography for workspace chrome, pouch, headers, and transient panels.
/// Consistent stroke weight and optical point sizing without custom SVG overrides.
@MainActor enum WorkspaceIcons {
    static let usesCustomSVGOverrides = false

    /// Canonical SF Symbol identifiers used across workspace chrome, pouch, headers, and interactions.
    static let canonicalSymbols: [String] = [
        "folder",
        "folder.badge.plus",
        "person",
        "person.2",
        "person.2.fill",
        "arrow.triangle.branch",
        "point.topleft.down.curvedto.point.bottomright.up",
        "sparkles",
        "magnifyingglass",
        "circle.lefthalf.filled",
        "rectangle.split.3x1",
        "plus",
        "minus",
        "xmark",
        "doc.text",
        "doc.text.fill",
        "doc.on.doc",
        "doc.badge.arrow.up",
        "doc.text.magnifyingglass",
        "align.vertical.center",
        "eye",
        "text.quote",
        "wand.and.stars",
        "arrow.up.forward.square",
        "chevron.up",
        "chevron.down",
        "line.3.horizontal",
        "slider.horizontal.3",
        "ellipsis",
        "square.and.pencil",
        "clock.arrow.circlepath",
        "arrow.down.right.and.arrow.up.left",
        "text.book.closed",
        "checkmark.seal",
        "command",
        "text.magnifyingglass",
        "gearshape",
        "text.alignleft",
        "text.bubble",
        "pencil",
        "map",
        "arrow.up.arrow.down",
        "square.grid.2x2",
        "viewfinder",
        "text.line.first.and.arrowtriangle.forward",
        "bookmark",
        "bookmark.fill",
        "sun.max",
        "moon",
        "arrow.counterclockwise",
        "book.closed",
        "sidebar.right",
    ]

    /// Legacy Lucide aliases retained only as safe fallbacks to native macOS SF Symbols.
    private static let legacyAliases: [String: String] = [
        "grip-vertical": "line.3.horizontal",
        "file-symlink": "doc.badge.arrow.up",
    ]

    private struct CacheKey: Hashable {
        let name: String
        let sizeTenths: Int
        let weightRaw: CGFloat
    }

    private static var cache: [CacheKey: NSImage] = [:]

    static func resolvedSystemSymbolName(for symbol: String) -> String {
        legacyAliases[symbol] ?? symbol
    }

    static func image(
        _ symbol: String,
        size: CGFloat = 14,
        weight: NSFont.Weight = .regular
    ) -> NSImage? {
        let resolved = resolvedSystemSymbolName(for: symbol)
        let key = CacheKey(
            name: resolved,
            sizeTenths: Int((size * 10).rounded()),
            weightRaw: weight.rawValue
        )
        if let cached = cache[key] {
            return cached.copy() as? NSImage
        }
        guard let base = NSImage(systemSymbolName: resolved, accessibilityDescription: nil) else {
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
        Image(systemName: WorkspaceIcons.resolvedSystemSymbolName(for: name))
            .font(.system(size: size, weight: weight))
            .imageScale(.medium)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
