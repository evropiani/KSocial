import SwiftUI

extension Color {
    /** An opaque colour from 0xRRGGBB. */
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255,
            opacity: 1
        )
    }
}

/**
 * KSocial's palette, the same as Kultr's: cream pages and warm black text in
 * light mode, warm charcoal in dark, pure black in Midnight, and one orange
 * for whatever you can tap. Colour is otherwise flat; the profile pictures
 * are the colourful thing on screen.
 */
struct KColors: Equatable {
    var dark: Bool
    var midnight: Bool
    var accent: Color
    var onAccent: Color
    var background: Color
    var elevated: Color
    var ink: Color
    var ink2: Color
    var ink3: Color
    var ink4: Color
    var line: Color
    var sand: Color
    var danger: Color
    var success: Color
    var warning: Color
    /** Behind the logo: the icon's cream, charcoal, or black in Midnight. */
    var logoBackground: Color
    var logoGlyph: Color

    var accentSoft: Color { accent.opacity(dark ? 0.2 : 0.12) }

    static func make(dark: Bool, midnight: Bool) -> KColors {
        if dark {
            let ink = Color(hex: 0xF3EDE2)
            return KColors(
                dark: true,
                midnight: midnight,
                accent: Color(hex: 0xFF7A3D),
                onAccent: Color(hex: 0x1F1A14),
                background: Color(hex: midnight ? 0x000000 : 0x1C1A17),
                elevated: Color(hex: midnight ? 0x0E0D0B : 0x26231F),
                ink: ink,
                ink2: ink.opacity(0.7),
                ink3: ink.opacity(0.5),
                ink4: ink.opacity(0.26),
                line: ink.opacity(midnight ? 0.12 : 0.1),
                sand: ink.opacity(0.1),
                danger: Color(hex: 0xFF5F57),
                success: Color(hex: 0x45D67A),
                warning: Color(hex: 0xFFBD2E),
                logoBackground: Color(hex: midnight ? 0x000000 : 0x1C1A17),
                logoGlyph: Color(hex: 0xFF7A3D)
            )
        }
        let ink = Color(hex: 0x1F1A14)
        return KColors(
            dark: false,
            midnight: false,
            accent: Color(hex: 0xC2410C),
            onAccent: .white,
            background: Color(hex: 0xF6F0E5),
            elevated: Color(hex: 0xFFFCF6),
            ink: ink,
            ink2: Color(hex: 0x5A5046),
            ink3: Color(hex: 0x6E6255),
            ink4: Color(hex: 0xA89C8D),
            line: ink.opacity(0.12),
            sand: Color(hex: 0xEADFCC),
            danger: Color(hex: 0xC4322A),
            success: Color(hex: 0x1E8A4C),
            warning: Color(hex: 0xA86A00),
            logoBackground: Color(hex: 0xF0EDDC),
            logoGlyph: Color(hex: 0xE15605)
        )
    }

    static let fallback = KColors.make(dark: false, midnight: false)
}

private struct KColorsKey: EnvironmentKey {
    static let defaultValue = KColors.fallback
}

extension EnvironmentValues {
    var ks: KColors {
        get { self[KColorsKey.self] }
        set { self[KColorsKey.self] = newValue }
    }
}

enum KRadius {
    static let card: CGFloat = 20
    static let control: CGFloat = 14
}

extension View {
    /** A raised card on the page: paper in light mode, a lifted charcoal in dark. */
    func ksCard(_ c: KColors, padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .background(c.elevated, in: RoundedRectangle(cornerRadius: KRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: KRadius.card, style: .continuous)
                    .strokeBorder(c.line, lineWidth: 1)
            )
    }

    /** A page in the app's background colour, for lists and forms too. */
    func ksPage(_ c: KColors) -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(c.background.ignoresSafeArea())
    }
}

/** The big orange button. */
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.ks) private var c
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(c.onAccent)
            .background(c.accent.opacity(enabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: KRadius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/** A sand-coloured button for second choices, like Apple Music's Shuffle. */
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.ks) private var c

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .foregroundStyle(c.accent)
            .background(c.sand, in: RoundedRectangle(cornerRadius: KRadius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
