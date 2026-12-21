import AppKit
import SwiftUI

/// PhoneDeck's look: the school console's "sea and sand" (school_bus_BE public/console/css/look-sea.css),
/// light or dark following the Mac. Sea-blue accent, a teal side bar, sand and sun touches.
enum Theme {
    // Surfaces (--sb-bg, --sb-bg-2, --sb-surface, --sb-border, --sb-border-strong)
    static let background = Color.dynamic(light: 0xF2FAFA, dark: 0x0B1D21)
    static let background2 = Color.dynamic(light: 0xE5F4F5, dark: 0x0F262B)
    static let card = Color.dynamic(light: 0xFFFFFF, dark: 0x11292E)
    static let cardHover = Color.dynamic(light: 0xF7FCFC, dark: 0x16333A)
    static let stroke = Color.dynamic(light: 0xCFE8EA, dark: 0x21444B)
    static let strokeStrong = Color.dynamic(light: 0xB6DADE, dark: 0x2C565E)
    // Text (--sb-text, --sb-text-3)
    static let text = Color.dynamic(light: 0x0C2E36, dark: 0xE8F6F7)
    static let muted = Color.dynamic(light: 0x4C6B72, dark: 0x8FB2B6)
    // Accent (--sb-accent, --sb-accent-2, --sb-on-accent, the --sb-grad stops)
    static let accent = Color.dynamic(light: 0x0A6F8A, dark: 0x4CC3D4)
    static let accent2 = Color.dynamic(light: 0x07566B, dark: 0x8AD9E4)
    static let onAccent = Color.dynamic(light: 0xFFFFFF, dark: 0x0B1D21)
    static let gradStart = Color.dynamic(light: 0x0D83A2, dark: 0x6DD0DE)
    static let accentSoft = Color.dynamic(light: 0x0A6F8A, dark: 0x4CC3D4, alpha: 0.12)
    // The side menu (--sea-rail, --sea-rail-2, --sea-rail-ink, --sea-rail-ink-2)
    static let rail = Color.dynamic(light: 0x0B7F8C, dark: 0x0D3A41)
    static let rail2 = Color.dynamic(light: 0x08646F, dark: 0x0A2C32)
    static let railInk = Color.dynamic(light: 0xE6FAFB, dark: 0xE3F6F8)
    static let railInk2 = Color.dynamic(light: 0xB7E6EA, dark: 0x9FCFD5)
    /// The selected item on the side menu: a white pill (light), a deep teal one (dark).
    static let railActive = Color.dynamic(light: 0xFFFFFF, dark: 0x155660)
    static let railActiveInk = Color.dynamic(light: 0x08646F, dark: 0xFFFFFF)
    // Sea and sand touches (--sea-sand, --sea-sun, --sea-sky-1/2)
    static let sand = Color.dynamic(light: 0xE3C99A, dark: 0x6E5F45)
    static let sun = Color(hex: 0xFFC93C)
    static let sunInk = Color(hex: 0x0C2E36)
    static let sky1 = Color.dynamic(light: 0xC9EEF3, dark: 0x0F3A41)
    static let sky2 = Color.dynamic(light: 0xE7F7F8, dark: 0x0D2A30)
    // Safety colours keep their meaning (--sb-red, --sb-amber-text)
    static let danger = Color.dynamic(light: 0xC62828, dark: 0xDC2626)
    static let warning = Color.dynamic(light: 0x8A5300, dark: 0xF0B44C)
    static let shadow = Color.dynamic(light: 0x0C2E36, dark: 0x000000, alpha: 0.10)

    /// The console's main-button gradient.
    static var gradient: LinearGradient {
        LinearGradient(colors: [gradStart, accent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Width of the button bar beside a phone's screen.
    static let railWidth: CGFloat = 52
    /// The side bar with a label under each button.
    static let railWidthLabeled: CGFloat = 74
    static func railWidth(labels: Bool) -> CGFloat { labels ? railWidthLabeled : railWidth }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// One colour for the Mac's light appearance, another for dark.
    static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        func ns(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light)
        })
    }
}

/// The main action on a card ("View"): the console's sea-blue pill.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(enabled ? Theme.onAccent : Theme.muted)
            .padding(.horizontal, 18).padding(.vertical, 7)
            .background {
                if enabled {
                    Capsule().fill(Theme.gradient).opacity(configuration.isPressed ? 0.8 : 1)
                        .shadow(color: Theme.accent.opacity(0.35), radius: 4, y: 2)
                } else {
                    Capsule().fill(Theme.accentSoft)
                }
            }
            .contentShape(Capsule())
    }
}

/// A quieter action (Wi-Fi, Unlink, Refresh): the console's outlined "ghost" pill.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(enabled ? (hovering ? Theme.accent2 : Theme.text) : Theme.muted)
            .padding(.horizontal, 13).padding(.vertical, 6)
            .background(Capsule().fill(configuration.isPressed ? Theme.accentSoft : Theme.card))
            .overlay(Capsule().stroke(hovering && enabled ? Theme.accent : Theme.strokeStrong))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

/// One button on a phone window's side bar: light ink on teal; "on" is the console's
/// active-menu pill (white in light mode). Recording uses the alarm red.
/// Whether the side bars show a label under each button (one setting for all windows).
enum RailLabels {
    static let key = "railShowsLabels"
}

struct RailButton: View {
    /// Tooltip: the full description, with the shortcut.
    let title: String
    /// The short name shown under the icon when labels are on.
    var label: String? = nil
    let symbol: String
    var isOn = false
    var alarm = false
    let action: () -> Void
    @State private var hovering = false
    @AppStorage(RailLabels.key) private var showLabels = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                if showLabels, let label {
                    Text(label)
                        .font(.system(size: 9.5, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
                .frame(width: showLabels ? 64 : 36, height: showLabels ? 44 : 34)
                .foregroundStyle(isOn ? (alarm ? Color.white : Theme.railActiveInk) : (hovering ? Color.white : Theme.railInk))
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(isOn ? (alarm ? Theme.danger : Theme.railActive)
                               : (hovering ? Color.white.opacity(0.14) : .clear)))
                .shadow(color: isOn ? Color.black.opacity(0.18) : .clear, radius: 3, y: 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The vertical button bar on the right of a phone's screen, like the console's side menu.
struct SideRail<Content: View>: View {
    @ViewBuilder let content: Content
    @AppStorage(RailLabels.key) private var showLabels = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                content
                RailDivider()
                RailButton(title: showLabels ? "Hide the button labels" : "Show a label under each button",
                           label: "Labels", symbol: "textformat") { showLabels.toggle() }
            }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
        }
        .frame(width: Theme.railWidth(labels: showLabels))
        .contextMenu {
            Toggle("Show Button Labels", isOn: $showLabels)
        }
        .frame(maxHeight: .infinity)
        .background(LinearGradient(colors: [Theme.rail, Theme.rail2], startPoint: .top, endPoint: .bottom))
    }
}

struct RailDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.22)).frame(width: 24, height: 1).padding(.vertical, 5)
    }
}

/// A short message floating over the bottom of a phone's screen.
struct NoticeView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Theme.card))
            .overlay(Capsule().stroke(Theme.strokeStrong))
            .shadow(color: Theme.shadow, radius: 8, y: 3)
            .padding(.horizontal, 12)
    }
}

/// What a phone window shows when it can't connect, with a retry button.
struct FailureView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 28)).foregroundStyle(Theme.warning)
            Text(message)
                .font(.system(size: 12))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .foregroundStyle(Theme.text)
            Button("Try Again", action: retry).buttonStyle(PrimaryButtonStyle())
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.stroke))
        .padding()
    }
}
