import SwiftUI

/// Shared by the workspace, share sheet and Live Activity. Keep record metadata
/// independent of action tint, priority, error colors and user-chosen category colors.
enum RecordTimeColor {
    private struct Tone: ShapeStyle, Hashable {
        let light: UInt32
        let dark: UInt32
        let increasedContrast: UInt32

        func resolve(in environment: EnvironmentValues) -> Color.Resolved {
            let lightValue = environment.colorSchemeContrast == .increased ? increasedContrast : light
            let value = environment.colorScheme == .dark ? dark : lightValue
            return .init(red: Float(value >> 16) / 255, green: Float((value >> 8) & 255) / 255,
                         blue: Float(value & 255) / 255)
        }
    }

    private static let blue = Tone(light: 0x4269e1, dark: 0x86a7ff, increasedContrast: 0x244bb6)
    static let scheduled = Color(blue)
    static let overdue = Color(Tone(light: 0xd94045, dark: 0xff7777, increasedContrast: 0xaf2230))
    static let metadata = Color(Tone(light: 0x85858b, dark: 0xaaa9ae, increasedContrast: 0x55555d))

    #if os(macOS)
    static let scheduledNative = NSColor(scheduled)
    #else
    static let scheduledNative = UIColor(scheduled)
    #endif

    // Keep the native and rich-text editors on the same palette after switching input modes.
    static var highlightCSS: String {
        """
        :root { --record-date: #\(String(blue.light, radix: 16)); }
        @media (prefers-contrast: more) { :root { --record-date: #\(String(blue.increasedContrast, radix: 16)); } }
        @media (prefers-color-scheme: dark) { :root { --record-date: #\(String(blue.dark, radix: 16)); } }
        """
    }

    static func deadline(_ date: Date?, now: Date = .now, calendar: Calendar = .current) -> Color {
        guard let date else { return metadata }
        return calendar.compare(date, to: now, toGranularity: .day) == .orderedAscending ? overdue : scheduled
    }
}
