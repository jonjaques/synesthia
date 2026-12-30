import SwiftUI

// What everything over the canvas is made of. DESIGN.md says why it looks like this.

/// Both pods are exactly this tall, so that they read as one band along the bottom, side by side or stacked. The two
/// lines of text next to a cover set it.
let chromePodHeight: CGFloat = 56

/// Between whatever is over the canvas and the sides of the window.
nonisolated let chromeMargin: CGFloat = 16

/// The corners of a pod and of what lies in it. The picture at its end is this far from the edge, and its own corners
/// are as much rounder as it takes for the two curves to be concentric.
enum PodShape {
    static let corner: CGFloat = 16
    static let inset: CGFloat = 6
    /// The picture at the leading end.
    static let picture = chromePodHeight - 2 * inset
    static let pictureCorner = corner - inset
    /// Of a button with words on it at the trailing end, and how far it is from the edge.
    static let buttonInset: CGFloat = 10
    static let buttonCorner = corner - buttonInset
}

extension View {
    /// The background of everything that floats over the canvas: Liquid Glass, which stands out from whatever moves
    /// behind it. This is the one place that says so, for all of it to stay alike.
    ///
    /// `interactive` lights up where it is pressed, for what has controls in it.
    func chromeGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }

    /// The foreground that all of it shares. Nobody sees the shadow against dark glass, and it is what keeps white
    /// words readable when a bright picture lights the glass up from behind. It goes inside of `chromeGlass`, or the
    /// shadow falls on the glass instead of the words.
    func chromeForeground() -> some View {
        foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }

    /// Makes more of a control clickable without anything around it moving. Keep `horizontal` below half the gap to the
    /// next one, or the two overlap.
    func hitTarget(horizontal: CGFloat, vertical: CGFloat) -> some View {
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(.rect)
            .padding(.horizontal, -horizontal)
            .padding(.vertical, -vertical)
    }
}

/// White, the stronger the more it matters. With Increase Contrast there is no faint one: whatever is quiet at other
/// times is nearly as strong as the rest.
struct ChromeInk: ShapeStyle {
    let strength: Double

    func resolve(in environment: EnvironmentValues) -> Color {
        .white.opacity(environment.colorSchemeContrast == .increased ? 0.7 + 0.3 * strength : strength)
    }
}

extension ShapeStyle where Self == ChromeInk {
    static func ink(_ strength: Double) -> ChromeInk { ChromeInk(strength: strength) }
}

/// A light surface behind something in a pod, such as a button or what the keyboard is on.
struct ChromeWash: ShapeStyle {
    let strength: Double

    func resolve(in environment: EnvironmentValues) -> Color {
        .white.opacity(environment.colorSchemeContrast == .increased ? min(2 * strength, 0.5) : strength)
    }
}

extension ShapeStyle where Self == ChromeWash {
    static func wash(_ strength: Double) -> ChromeWash { ChromeWash(strength: strength) }
}

/// The line between two groups in a pod. A `Divider` has the system's color, which is a hard dark scratch on glass.
struct PodDivider: View {
    var body: some View {
        Capsule()
            .fill(.wash(0.18))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 2)
    }
}

/// Every button that is only a symbol: the same round target, and a soft disc under the pointer. The frame has one size
/// for all of them, so that they look alike in both pods.
///
/// `prominent` is for play and pause, which is a filled disc itself. It needs none behind it and is as white as can be,
/// while the others stand back a little.
struct ChromeIconButtonStyle: ButtonStyle {
    var size: CGFloat = 15
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Glyph(configuration: configuration, size: size, prominent: prominent)
    }

    private struct Glyph: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let diameter = prominent ? size + 6 : 32

            configuration.label
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.ink(!isEnabled ? 0.35 : prominent || hovering ? 1 : 0.78))
                .frame(width: diameter, height: diameter)
                .background {
                    if !prominent {
                        Circle().fill(.wash(configuration.isPressed ? 0.18 : hovering ? 0.1 : 0))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                // A little more than what is lit up, up to the next one: there are 8 points between them.
                .contentShape(Circle().inset(by: -4))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

/// A button with words on it. Unlike a symbol it has a surface at rest, because it is there to be found and not to be
/// remembered.
struct ChromeLabelButtonStyle: ButtonStyle {
    var height = chromePodHeight - 2 * PodShape.buttonInset

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, height: height)
    }

    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let height: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: PodShape.buttonCorner)
            let fill = !isEnabled ? 0.08 : configuration.isPressed ? 0.32 : hovering ? 0.24 : 0.16

            configuration.label
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: height)
                .background(.wash(fill), in: shape)
                .opacity(isEnabled ? 1 : 0.62)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}
