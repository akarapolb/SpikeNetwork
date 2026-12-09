import SwiftUI
import UIKit

/// The Spike Connect palette ("quiet ink, one signal"), matching `android/.../Theme.kt`
/// and `desktop/ui/app.css`. Light and dark adapt automatically to iOS appearance.
enum SpikeColor {
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        })
    }

    private static func fixed(_ hex: UInt32) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }

    static let bg = dynamic(light: 0xFFFFFF, dark: 0x111516)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x111516)
    static let subtle = dynamic(light: 0xEEF0F0, dark: 0x1E2427)
    static let border = dynamic(light: 0xE4E7E8, dark: 0x22292B)
    static let borderStrong = dynamic(light: 0xCFD5D7, dark: 0x343D40)

    static let text = dynamic(light: 0x0D1416, dark: 0xF0F3F3)
    static let muted = dynamic(light: 0x657175, dark: 0x8C989C)
    static let avatarBg = dynamic(light: 0xEEF0F0, dark: 0x1E2427)
    static let avatarText = dynamic(light: 0x4B565A, dark: 0xB4BEC1)

    /// Ink: buttons, selection, outgoing bubbles.
    static let accent = dynamic(light: 0x0D1416, dark: 0xF0F3F3)
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x0A0D0E)
    static let bubbleOut = dynamic(light: 0x0D1416, dark: 0xF0F3F3)
    static let onBubbleOut = dynamic(light: 0xFFFFFF, dark: 0x0A0D0E)

    /// Signal teal: verified, encrypted, connected.
    static let teal = dynamic(light: 0x00786F, dark: 0x56CFC1)

    /// Amber: needs approval / waiting.
    static let amberText = dynamic(light: 0x7A4A00, dark: 0xF0CB86)
    static let amberBg = dynamic(light: 0xFAF0DA, dark: 0x2E2410)
    static let amberBorder = dynamic(light: 0xE4C98F, dark: 0x9A7330)

    /// Red: unverified / danger / key changed.
    static let redText = dynamic(light: 0x6E1F1C, dark: 0xF6C4C1)
    static let redBg = dynamic(light: 0xF8E3E0, dark: 0x3A1B1A)
    static let danger = dynamic(light: 0xB93A2E, dark: 0xF0867B)

    /// Brand mark keeps its signature colours in both themes.
    static let markBg = fixed(0x0B1113)
    static let mark = fixed(0x2FEBD3)
}

enum SpikeFont {
    static func regular(_ size: CGFloat) -> Font {
        .custom("Geist-Regular", size: size)
    }

    static func medium(_ size: CGFloat) -> Font {
        .custom("Geist-Medium", size: size)
    }

    static func semibold(_ size: CGFloat) -> Font {
        .custom("Geist-SemiBold", size: size)
    }

    static func mono(_ size: CGFloat) -> Font {
        .custom("GeistMono-Regular", size: size)
    }

    static func monoMedium(_ size: CGFloat) -> Font {
        .custom("GeistMono-Medium", size: size)
    }
}

enum TimeFormat {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()

    private static let mediumDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static func listTime(_ ms: Int64) -> String {
        guard ms > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return "Yesterday"
        }
        if Date().timeIntervalSince(date) < 6 * 86_400 {
            return weekdayFormatter.string(from: date)
        }
        return shortDateFormatter.string(from: date)
    }

    static func dayLabel(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return mediumDateFormatter.string(from: date)
    }

    static func clock(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        return timeFormatter.string(from: date)
    }

    static func sameDay(_ a: Int64, _ b: Int64) -> Bool {
        let da = Date(timeIntervalSince1970: Double(a) / 1000.0)
        let db = Date(timeIntervalSince1970: Double(b) / 1000.0)
        return Calendar.current.isDate(da, inSameDayAs: db)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func formatAmount(cents: Int64, currency: String? = nil) -> String {
        let whole = cents / 100
        let frac = abs(cents % 100)
        let num = String(format: "%lld.%02lld", whole, frac)
        if let currency, !currency.isEmpty {
            return "\(num) \(currency)"
        }
        return num
    }
}
