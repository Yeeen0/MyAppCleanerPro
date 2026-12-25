import SwiftUI

/// Consistent solid canvas background behind every detail screen (`#F6F7F9` Light / `#16191E` Dark).
struct CanvasBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        AppPalette.resolve(scheme: scheme, contrast: contrast).canvas
            .ignoresSafeArea()
    }
}

/// Floating bottom collection / overlay surface.
/// Uses macOS 26 Liquid Glass when compiled with a compatible SDK (`ACP_GLASS_SDK`) and macOS 26+,
/// `.regularMaterial` on macOS 14–15, and solid `panel` when `Reduce Transparency` is enabled.
struct FloatingGlassSurface<Content: View>: View {
    var cornerRadius: CGFloat = DesignMetrics.radiusFloating
    var paddingHorizontal: CGFloat = 16
    var paddingVertical: CGFloat = 11
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let palette = AppPalette.resolve(scheme: scheme, contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        let inner = content()
            .padding(.horizontal, paddingHorizontal)
            .padding(.vertical, paddingVertical)

        #if compiler(>=6.2) && ACP_GLASS_SDK
        if #available(macOS 26, *), !reduceTransparency {
            GlassEffectContainer(spacing: 12) {
                inner
                    .glassEffect(.regular, in: shape)
            }
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.10), radius: 14, x: 0, y: 4)
        } else {
            standardSurface(inner: inner, shape: shape, palette: palette)
        }
        #else
        standardSurface(inner: inner, shape: shape, palette: palette)
        #endif
    }

    @ViewBuilder
    private func standardSurface<V: View>(inner: V, shape: RoundedRectangle, palette: AppPalette) -> some View {
        if reduceTransparency {
            inner
                .background(palette.panel, in: shape)
                .overlay(shape.strokeBorder(palette.hairline, lineWidth: contrast == .increased ? 1.2 : 1.0))
        } else {
            inner
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(palette.hairline.opacity(0.9), lineWidth: contrast == .increased ? 1.2 : 0.8))
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.24 : 0.10), radius: 14, x: 0, y: 4)
        }
    }
}
