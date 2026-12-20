import SwiftUI

private struct PrismGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let selected: Bool
    let interactive: Bool
    let tint: Color

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    selected ? tint.opacity(0.45) : Color(red: 0.11, green: 0.12, blue: 0.17).opacity(0.96),
                    in: .capsule
                )
                .overlay {
                    Capsule()
                        .strokeBorder(
                            selected ? tint.opacity(0.85) : Color.white.opacity(0.28),
                            lineWidth: 0.85
                        )
                }
        } else {
            let base: Glass = selected ? .regular.tint(tint.opacity(0.45)) : .regular
            let styled: Glass = interactive ? base.interactive() : base
            content.glassEffect(styled, in: .capsule)
        }
    }
}

private struct PrismGlassCardModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let cornerRadius: CGFloat
    let interactive: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Color(red: 0.09, green: 0.10, blue: 0.14).opacity(0.96),
                    in: .rect(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.85)
                }
        } else {
            let styled: Glass = interactive ? .regular.interactive() : .regular
            content.glassEffect(styled, in: .rect(cornerRadius: cornerRadius))
        }
    }
}

private struct PrismGlassHUDModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.96),
                    in: .rect(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
        } else {
            content
                .glassEffect(
                    .regular.tint(Color(red: 0.04, green: 0.05, blue: 0.08).opacity(0.54)),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .glassEffectTransition(.identity)
                .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
        }
    }
}

private struct PrismFloatingCinemaBarModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let cornerRadius: CGFloat
    let highlighted: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Color(red: 0.06, green: 0.07, blue: 0.10).opacity(highlighted ? 0.99 : 0.96),
                    in: .rect(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(highlighted ? 0.44 : 0.28), lineWidth: 0.9)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(highlighted ? 0.62 : 0.52), radius: highlighted ? 30 : 24, x: 0, y: 12)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: highlighted)
        } else {
            content
                .glassEffect(
                    .regular.tint(Color(red: 0.04, green: 0.05, blue: 0.08).opacity(highlighted ? 0.68 : 0.52)),
                    in: .rect(cornerRadius: cornerRadius)
                )
                .glassEffectTransition(.identity)
                .overlay {
                    if highlighted {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.24), Color.white.opacity(0.05)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: .black.opacity(highlighted ? 0.60 : 0.48), radius: highlighted ? 30 : 24, x: 0, y: 12)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: highlighted)
        }
    }
}

extension View {
    func prismGlassCapsule(
        selected: Bool = false,
        interactive: Bool = true,
        tint: Color = .accentColor
    ) -> some View {
        modifier(PrismGlassCapsuleModifier(selected: selected, interactive: interactive, tint: tint))
    }

    func prismGlassCard(cornerRadius: CGFloat = 18, interactive: Bool = false) -> some View {
        modifier(PrismGlassCardModifier(cornerRadius: cornerRadius, interactive: interactive))
    }

    func prismGlassHUD(cornerRadius: CGFloat = 18) -> some View {
        modifier(PrismGlassHUDModifier(cornerRadius: cornerRadius))
    }

    func prismFloatingCinemaBar(cornerRadius: CGFloat = 24, highlighted: Bool = false) -> some View {
        modifier(PrismFloatingCinemaBarModifier(cornerRadius: cornerRadius, highlighted: highlighted))
    }

    @ViewBuilder
    func prismGlassButton(prominent: Bool = false) -> some View {
        if prominent {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.glass)
        }
    }
}

/// Tactile circular/capsule icon button designed specifically for floating dark-glass cinema overlays.
/// Shows crisp hover bloom and active accent ring without heavy desktop bevel chrome.
struct CinemaHUDButtonStyle: ButtonStyle {
    var size: CGFloat = 32
    var isHero: Bool = false
    var isActive: Bool = false
    var tint: Color = .accentColor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(isHero ? .system(size: size <= 34 ? 14.5 : 18, weight: .bold) : .system(size: size <= 26 ? 12.5 : 13.5, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(backgroundFill(pressed: configuration.isPressed))
            }
            .overlay {
                if isHero || isActive || isHovered {
                    Circle()
                        .strokeBorder(
                            isHero ? Color.white.opacity(0.35) : (isActive ? tint.opacity(0.7) : Color.white.opacity(0.18)),
                            lineWidth: isHero ? 1.0 : 0.75
                        )
                }
            }
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.91 : (isHovered ? 1.06 : 1.0)))
            .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.25), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
            .contentShape(Circle())
            .onHover { isHovered = $0 }
    }

    private var foregroundColor: Color {
        if isHero { return .black }
        if isActive { return .white }
        return isHovered ? .white : .white.opacity(0.88)
    }

    private func backgroundFill(pressed: Bool) -> Color {
        if isHero {
            return pressed ? Color.white.opacity(0.82) : Color.white.opacity(isHovered ? 1.0 : 0.94)
        }
        if isActive {
            return tint.opacity(pressed ? 0.65 : (isHovered ? 0.85 : 0.72))
        }
        if pressed {
            return Color.white.opacity(0.24)
        }
        return isHovered ? Color.white.opacity(0.16) : Color.clear
    }
}

extension View {
    func cinemaHUDButton(
        size: CGFloat = 32,
        hero: Bool = false,
        active: Bool = false,
        tint: Color = .accentColor
    ) -> some View {
        self.buttonStyle(CinemaHUDButtonStyle(size: size, isHero: hero, isActive: active, tint: tint))
    }
}

/// Unified hover-reactive icon label for HUD `Menu` triggers so menus match `CinemaHUDButtonStyle` tactilely.
struct CinemaHUDMenuIcon: View {
    let systemName: String
    var size: CGFloat = 30
    var foreground: Color = .white.opacity(0.92)
    var isActive: Bool = false
    var tint: Color = .accentColor

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size <= 26 ? 12.5 : 13.5, weight: .semibold))
            .foregroundStyle(isActive ? .white : (isHovered ? .white : foreground))
            .frame(width: size, height: size)
            .background {
                Circle()
                    .fill(
                        isActive
                            ? tint.opacity(isHovered ? 0.85 : 0.72)
                            : (isHovered ? Color.white.opacity(0.16) : Color.clear)
                    )
            }
            .overlay {
                if isActive || isHovered {
                    Circle()
                        .strokeBorder(
                            isActive ? tint.opacity(0.70) : Color.white.opacity(0.18),
                            lineWidth: 0.75
                        )
                }
            }
            .scaleEffect(reduceMotion ? 1.0 : (isHovered ? 1.06 : 1.0))
            .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.25), value: isHovered)
            .contentShape(Circle())
            .onHover { isHovered = $0 }
    }
}

@MainActor
@discardableResult
func prismAnimate<Result>(
    _ reduceMotion: Bool,
    _ animation: Animation? = .default,
    _ body: () throws -> Result
) rethrows -> Result {
    if reduceMotion {
        return try body()
    }
    return try withAnimation(animation, body)
}
