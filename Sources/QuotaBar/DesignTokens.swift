import AppKit
import SwiftUI
import QuotaCore

/// Single source of truth for spacing, corner radii and surface treatment.
/// Radii are tiered on purpose — tiles, cards and the panel itself should not
/// all round to the same value — and every card uses a fill *or* a border,
/// never both.
enum Design {
    // 4pt grid.
    static let space1: CGFloat = 4
    static let space2: CGFloat = 8
    static let space3: CGFloat = 12
    static let space4: CGFloat = 16
    static let space6: CGFloat = 24

    // Radius tiers.
    /// Half of `fieldHeight`: controls are capsules, as macOS 26 draws them.
    static let radiusField: CGFloat = 15
    static let radiusTile: CGFloat = 8
    static let radiusCard: CGFloat = 10
    static let radiusPanel: CGFloat = 14
    /// The settings window's glass cards and its floating sidebar.
    static let radiusGlass: CGFloat = 20

    // Settings window metrics. A form only reads as a form when every control
    // in it is the same height and starts at the same x.
    static let fieldHeight: CGFloat = 30
    /// A segmented switch in a settings row: 100pt an option, so a card's
    /// switches line up by how many choices they hold rather than by
    /// whatever width each was once given. An option whose label needs more
    /// — "Download in background" — widens every option to fit it; the row
    /// never takes more than 450.
    static func segmentWidth(labels: [String], slots: Int? = nil) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let widest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let option = max(100, (widest + 24).rounded(.up))
        return min(CGFloat(max(slots ?? labels.count, 2)) * option, 450)
    }
    /// The gap between a control's edge and what sits inside it — the
    /// selection block in a segmented control. Inner corners are the outer
    /// radius less this, so the two curves stay concentric.
    static let controlInset: CGFloat = 3
    /// Drops a one-line 13pt label (16pt tall) to the centre of a field-height
    /// control beside it.
    static let rowLabelInset: CGFloat = 7
    static let labelColumn: CGFloat = 132
    static let sidebarWidth: CGFloat = 188
    /// Clears the traffic lights once the titlebar is transparent.
    static let titlebarInset: CGFloat = 34

    /// Low-contrast fill used for cards and tiles.
    static let surface = Color.primary.opacity(0.05)
    static let surfaceStrong = Color.primary.opacity(0.08)
    static let track = Color.primary.opacity(0.15)

    /// The settings window's ground where vibrancy cannot be drawn: snapshots,
    /// and Reduce Transparency. On screen it is `WindowBackdrop`.
    static var settingsBackground: Color {
        adaptive(light: "E9E8E8", dark: "242426")
    }

    /// One nav row; the selection capsule is this tall.
    static let sidebarRow: CGFloat = 34

    /// Specular edge on a glass surface, and the well behind a text field.
    /// Both are `Color.primary` derivatives so they invert with the appearance
    /// on their own — a fixed white hairline is invisible in light mode.
    static let glassEdge = Color.primary.opacity(0.12)
    static let fieldFill = Color.primary.opacity(0.04)

    /// The sliding selection in a segmented control.
    static let thumb = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.22) : NSColor(white: 1, alpha: 0.95)
    })

    /// A switch that is on. The one place a hue other than graphite is the
    /// point: on/off has to read at a glance down a column of switches, and
    /// graphite-on-grey did not. The same green the usage ramp starts from.
    static let switchOn = Color(hex: "34C759")

    /// Resolves per appearance: graphite-on-white in light mode, and the
    /// inverse in dark mode so the selection block never sinks into the window.
    static var accent: Color {
        adaptive(light: QuotaTheme.accentHex, dark: QuotaTheme.accentDarkHex)
    }

    static var ink: Color {
        adaptive(light: QuotaTheme.inkHex, dark: QuotaTheme.inkDarkHex)
    }

    /// The wordmark's face, Instrument Sans at semibold. It ships inside the
    /// bundle as a variable font (width and weight axes), in
    /// `Resources/fonts`, declared by `ATSApplicationFontsPath` in Info.plist.
    ///
    /// `Font.custom` falls back to the system font on its own when the family
    /// is not registered, which is exactly what the dev loop needs: it runs a
    /// bare binary with no bundle, so there is nothing to register a font from.
    /// Only ever used for the word "QuotaBar" — body text stays on the system
    /// face, which is what a macOS app should read as.
    static func wordmark(size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        Font.custom("Instrument Sans", size: size).weight(weight)
    }

    private static func adaptive(light: String, dark: String) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1)
    }
}
