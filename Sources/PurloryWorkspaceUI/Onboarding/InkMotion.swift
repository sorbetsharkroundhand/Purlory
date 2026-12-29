import SwiftUI

/// Shared effects for Stitch 01 through 02. Keep the dots outside the hit path.
struct InkDots: View {
    let color: Color
    var pitch: CGFloat = 3
    var body: some View {
        Canvas { context, size in
            for y in stride(from: pitch / 2, to: size.height, by: pitch) {
                for x in stride(from: pitch / 2, to: size.width, by: pitch) {
                    context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(color))
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct InkSettle: ViewModifier {
    let stage: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var shown = false
    func body(content: Content) -> some View {
        content.opacity(shown || reduced ? 1 : 0)
            .offset(y: shown || reduced ? 0 : 6)
            .onAppear {
                let delay = [0.02, 0.07, 0.12, 0.15][stage - 1]
                withAnimation(reduced ? nil : WorkspaceHTMLStyle.animation(stage == 4 ? 0.30 : 0.28)?.delay(delay)) {
                    shown = true
                }
            }
    }
}

extension View {
    func inkSettle(_ stage: Int) -> some View {
        modifier(InkSettle(stage: stage))
    }

    func inkHover(_ active: Bool, duration: Double, reduced: Bool) -> some View {
        animation(reduced ? nil : WorkspaceHTMLStyle.animation(duration), value: active)
    }
}

struct InkAction<Label: View>: View {
    let theme: PurloryTheme
    var prominent = true
    var arrow = true
    var height: CGFloat = 44
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                label()
                if arrow {
                    Image(systemName: "arrow.right").offset(x: hover && !reduced ? 3 : 0)
                        .inkHover(hover, duration: 0.18, reduced: reduced)
                }
            }
            .foregroundStyle(prominent ? theme.blueC.accessibleForegroundC : theme.inkC)
            .padding(.horizontal, arrow ? (height == 44 ? 24 : 16) : 0).frame(width: arrow ? nil : 44, height: height)
            .background(prominent ? theme.blueC : theme.editorSurfaceC.opacity(0.78), in: Capsule())
            .overlay {
                if prominent {
                    InkDots(color: .white.opacity(0.28), pitch: 4).clipShape(Capsule())
                        .opacity(hover ? 1 : 0).inkHover(hover, duration: 0.18, reduced: reduced)
                } else { Capsule().strokeBorder(theme.paperRimC, lineWidth: 1) }
            }
            .shadow(
                color: hover ? theme.blueC.opacity(arrow ? 0.26 : 0.22) : .black.opacity(arrow ? 0 : 0.08),
                radius: hover ? 10 : 7,
                y: hover ? 8 : 4
            )
            .inkHover(hover, duration: 0.18, reduced: reduced)
            .offset(y: hover && !reduced ? -1 : 0)
            .inkHover(hover, duration: 0.16, reduced: reduced)
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct InkThemeButton: View {
    let theme: PurloryTheme
    let change: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button {
            WorkspaceThemeTransition.perform(
                in: NSApp.keyWindow,
                targetDark:!theme.isDark,
                reduceMotion: reduced,
                applyTheme: change
            )
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "circle.lefthalf.filled").font(.system(size: 12))
                    .rotationEffect(.degrees(theme.isDark ? 180 : 0))
                    .inkHover(theme.isDark, duration: 0.68, reduced: reduced)
                Text(theme.isDark ? "밝게" : "어둡게").purloryUIFont(12.5, .medium)
            }.foregroundStyle(theme.inkC).padding(.horizontal, 14).frame(height: 34)
                .background(theme.editorSurfaceC.opacity(0.65), in: Capsule())
                .overlay(Capsule().strokeBorder(theme.sepStrongC, lineWidth: 1))
        }.buttonStyle(.plain)
    }
}
