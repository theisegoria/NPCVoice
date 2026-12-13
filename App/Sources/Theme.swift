import SwiftUI

/// Spacing scale and shared shapes (see App/DESIGN.md).
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

enum Radius {
    static let control: CGFloat = 10
    static let card: CGFloat = 16
    static let bar: CGFloat = 22
}

extension View {
    /// Liquid Glass for floating controls, with the accessibility fallbacks the design note
    /// asks for: Reduce Transparency gets an opaque control fill, Increase Contrast adds a
    /// separator-coloured edge. Content never uses this; only controls that float over it.
    func floatingGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(FloatingGlass(shape: shape, tint: tint, interactive: interactive))
    }
}

private struct FloatingGlass<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        Group {
            if reduceTransparency {
                content.background(Color(nsColor: .controlBackgroundColor), in: shape)
            } else {
                content.glassEffect(glass, in: shape)
            }
        }
        .overlay {
            if contrast == .increased || reduceTransparency {
                shape.stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
    }

    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}
