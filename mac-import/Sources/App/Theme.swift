// Hyperfocal's look, as the web app has it (web/src/app.css): a darkroom of graphite
// surfaces that stay out of the photos' way, hairline borders, one iris accent, and the
// lens icon's spectrum used sparingly (the brand, progress). The type is the system's,
// which the web app's Inter was drawn after.

import AppKit
import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

enum Theme {
    // Surfaces, from the back forward.
    static let bg = Color(hex: 0x0C0D10)
    static let shell = Color(hex: 0x101115)
    static let surface = Color(hex: 0x121318)
    static let surface2 = Color(hex: 0x1A1C22)
    static let surface3 = Color(hex: 0x23262E)
    /// Inside a field: what can be typed in or changed stands out from the card it is on.
    static let field = Color(hex: 0x262A33)
    static let fieldBorder = Color.white.opacity(0.24)
    static let border = Color.white.opacity(0.07)
    static let borderStrong = Color.white.opacity(0.13)

    static let text = Color(hex: 0xECECF0)
    static let text2 = Color(hex: 0xA2A6AE)
    static let text3 = Color(hex: 0x6E727C)

    static let accent = Color(hex: 0x8E9CFF)
    static let accentStrong = Color(hex: 0x6372FF)
    static let accentBg = Color(hex: 0x6E7CFF, opacity: 0.12)
    static let accentBgStrong = Color(hex: 0x6E7CFF, opacity: 0.22)

    static let positive = Color(hex: 0x45D08C)
    static let negative = Color(hex: 0xFF6B6B)
    static let critical = Color(hex: 0xF7C35F)
    static let info = Color(hex: 0x4C8DFF)

    /// The colours of the lens in the icon.
    static let spectrumColors = [Color(hex: 0xFF9A3D), Color(hex: 0xFF4F8B), Color(hex: 0xA35BFF), Color(hex: 0x4F8CFF)]
    static let spectrum = LinearGradient(colors: spectrumColors, startPoint: .leading, endPoint: .trailing)

    static let radiusSmall: CGFloat = 6
    static let radius: CGFloat = 8
    static let radiusLarge: CGFloat = 12

    /// The windows' own colour, behind the title bar.
    static let nsShell = NSColor(srgbRed: 0x10 / 255.0, green: 0x11 / 255.0, blue: 0x15 / 255.0, alpha: 1)
    static let nsBg = NSColor(srgbRed: 0x0C / 255.0, green: 0x0D / 255.0, blue: 0x10 / 255.0, alpha: 1)
}

// MARK: Buttons

/// The web app's buttons: a hairline border on a raised surface; the primary one in the accent.
struct HFButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case ghost
        case danger
    }

    enum Size {
        case small
        case regular
        /// A page's main action.
        case large
    }

    var kind: Kind = .secondary
    var size: Size = .regular

    func makeBody(configuration: Configuration) -> some View {
        HFButtonBody(configuration: configuration, kind: kind, size: size)
    }
}

private struct HFButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: HFButtonStyle.Kind
    let size: HFButtonStyle.Size
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    private var foreground: Color {
        switch kind {
        case .primary: return Color.white
        case .secondary: return Theme.text
        case .ghost: return hovering ? Theme.text : Theme.text2
        case .danger: return Theme.negative
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: return Theme.accentStrong
        case .secondary: return hovering ? Theme.surface3 : Theme.surface2
        case .ghost: return hovering ? Theme.surface2 : Color.clear
        case .danger: return hovering ? Theme.negative.opacity(0.14) : Color.clear
        }
    }

    private var stroke: Color {
        switch kind {
        case .primary: return Color.white.opacity(0.10)
        case .secondary: return Theme.borderStrong
        case .ghost: return Color.clear
        case .danger: return hovering ? Theme.negative.opacity(0.45) : Theme.borderStrong
        }
    }

    /// The primary button's soft light from above, a little more of it under the pointer.
    private var sheen: LinearGradient {
        let top = kind == .primary ? (hovering ? 0.22 : 0.13) : 0.0
        return LinearGradient(colors: [Color.white.opacity(top), Color.white.opacity(0)], startPoint: .top, endPoint: .center)
    }

    private var height: CGFloat {
        switch size {
        case .small: return 26
        case .regular: return 30
        case .large: return 36
        }
    }

    private var font: Font {
        switch size {
        case .small: return .system(size: 12, weight: .medium)
        case .regular: return .system(size: 13, weight: .medium)
        case .large: return .system(size: 14, weight: .semibold)
        }
    }

    private var inset: CGFloat {
        switch size {
        case .small: return 9
        case .regular: return 13
        case .large: return 18
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size == .small ? Theme.radiusSmall : Theme.radius, style: .continuous)
        configuration.label
            .font(font)
            .lineLimit(1)
            .foregroundColor(foreground)
            .padding(.horizontal, inset)
            .frame(height: height)
            .background(fill)
            .background(kind == .danger ? Theme.surface2 : Color.clear)
            .overlay { sheen.allowsHitTesting(false) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(stroke, lineWidth: 1) }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 && isEnabled }
    }
}

extension Button {
    func hf(_ kind: HFButtonStyle.Kind = .secondary, _ size: HFButtonStyle.Size = .regular) -> some View {
        buttonStyle(HFButtonStyle(kind: kind, size: size))
    }
}

/// A square button with only a symbol in it (read again, remove).
struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(hovering ? Theme.text : Theme.text2)
                .frame(width: 30, height: 30)
                .background(hovering ? Theme.surface2 : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.42)
        .onHover { hovering = $0 && isEnabled }
        .help(help)
    }
}

// MARK: Small pieces

/// A one-pixel line between parts of a window.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.border).frame(height: 1)
    }
}

/// "WHERE IT GOES": the small spaced capitals the web app heads its lists with.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .kerning(0.9)
            .foregroundColor(Theme.text3)
    }
}

/// A count or a fact in a pill.
struct Chip: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = Theme.text2

    var body: some View {
        HStack(spacing: 5) {
            if let symbol = symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            }
            Text(text).font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1)
        }
        .foregroundColor(tint)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Theme.surface2)
        .clipShape(Capsule())
        .overlay { Capsule().strokeBorder(Theme.border, lineWidth: 1) }
        .fixedSize()
    }
}

/// A symbol on a small rounded tile.
struct IconTile: View {
    let symbol: String
    var tint: Color = Theme.text2
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundColor(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

/// A raised panel with a hairline around it.
struct CardBackground: ViewModifier {
    var radius: CGFloat = Theme.radiusLarge

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return content
            .background(Theme.surface)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.border, lineWidth: 1) }
    }
}

extension View {
    func card(radius: CGFloat = Theme.radiusLarge) -> some View {
        modifier(CardBackground(radius: radius))
    }
}

/// Progress as a line in the lens's spectrum (0…1).
struct SpectrumBar: View {
    let fraction: Double
    var height: CGFloat = 6

    private var clamped: CGFloat { CGFloat(min(max(fraction, 0), 1)) }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface3)
                Capsule()
                    .fill(Theme.spectrum)
                    .frame(width: clamped > 0 ? max(height, proxy.size.width * clamped) : 0)
                    .animation(.easeOut(duration: 0.3), value: fraction)
            }
        }
        .frame(height: height)
    }
}

/// The lens icon, as the app itself carries it.
struct LensIcon: View {
    var size: CGFloat

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// The lens and the name, as in the web app's top bar.
struct BrandMark: View {
    var body: some View {
        HStack(spacing: 9) {
            LensIcon(size: 26)
                .shadow(color: Theme.accentStrong.opacity(0.45), radius: 7, x: 0, y: 3)
            HStack(spacing: 5) {
                Text("Hyperfocal").font(.system(size: 15, weight: .semibold)).kerning(-0.2).foregroundColor(Theme.text)
                Text("Import").font(.system(size: 15, weight: .regular)).kerning(-0.2).foregroundColor(Theme.text2)
            }
        }
        .padding(.horizontal, 4)
        .fixedSize()
    }
}
