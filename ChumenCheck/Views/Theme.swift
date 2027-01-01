import SwiftUI
import UIKit

/// Night-ledger tokens: true-black canvas, warm neutral graphite surfaces,
/// warm-paper white ink, and one signal red reserved for attention/destruction
/// (unchecked or missed items, denied permissions, destructive actions).
/// The app is intentionally dark-only (see preferredColorScheme in the App).
enum Theme {
    static let ink = Color(red: 243.0 / 255.0, green: 243.0 / 255.0, blue: 239.0 / 255.0) // #F3F3EF
    static let accent = ink
    static let inkSecondary = Color(red: 161.0 / 255.0, green: 161.0 / 255.0, blue: 155.0 / 255.0) // #A1A19B
    static let inkTertiary = Color(red: 128.0 / 255.0, green: 128.0 / 255.0, blue: 122.0 / 255.0) // #80807A
    static let onAccent = Color.black
    static let pageBackground = Color.black
    static let surface = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 18.0 / 255.0) // #121212
    static let raisedSurface = Color(red: 27.0 / 255.0, green: 27.0 / 255.0, blue: 25.0 / 255.0) // #1B1B19
    static let inset = ink.opacity(0.07)
    static let hairline = ink.opacity(0.10)
    static let warningDot = Color(red: 255.0 / 255.0, green: 69.0 / 255.0, blue: 58.0 / 255.0) // #FF453A
    /// Native UISwitch keeps a white thumb, so a near-white track would erase
    /// the thumb. Mid-grey keeps the thumb (≈4.0:1) and track (4.7:1 on black)
    /// legible without leaving the monochrome palette.
    static let controlTint = inkTertiary
    static let cardRadius: CGFloat = 16
    static let controlRadius: CGFloat = 12
    static let rowSpacing: CGFloat = 8
}

struct CardStyle: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

extension View {
    func cardStyle(padding: CGFloat = 16) -> some View {
        modifier(CardStyle(padding: padding))
    }
}

struct InfoNote: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PrimaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 12)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.78 : 1.0))
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
    }
}

/// Secondary full-width action (used for the optional manual check so the
/// automatic flow, not a pre-departure tap, is the primary path).
struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .background(Theme.raisedSurface.opacity(configuration.isPressed ? 0.65 : 1.0))
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                    .strokeBorder(Theme.hairline.opacity(0.6), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
    }
}

/// Inline warm-paper button for permission / empty-state actions. Mirrors
/// `.bordered-btn.prominent` in the preview and avoids system borderedProminent
/// choosing a white label on our near-white tint.
struct ProminentActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.78 : 1.0))
            .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous))
    }
}

struct QuietIconTile: View {
    let symbolName: String
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(Theme.inset)
            Image(systemName: symbolName)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(Theme.accent)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
