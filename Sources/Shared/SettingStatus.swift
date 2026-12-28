import SwiftUI

/// A choice is not a successful connection. Always display its meaning in words too.
struct SettingStatus: Equatable {
    enum Tone {
        case quiet, choice, ok, attention, failure

        var color: Color {
            switch self {
            case .quiet: .secondary
            case .choice: .accentColor
            case .ok: .green
            case .attention: .orange
            case .failure: .red
            }
        }
    }

    let title: String
    let tone: Tone

    init(_ title: String, tone: Tone = .quiet) {
        self.title = title
        self.tone = tone
    }
}

struct SettingStateLabel: View {
    private let status: SettingStatus

    init(_ status: SettingStatus) { self.status = status }

    init(_ title: String, tone: SettingStatus.Tone = .quiet) {
        self.init(SettingStatus(title, tone: tone))
    }

    var body: some View {
        HStack(spacing: 6) {
            if status.tone != .quiet {
                Circle().fill(status.tone.color).frame(width: 6, height: 6).accessibilityHidden(true)
            }
            Text(status.title).monospacedDigit()
                .foregroundStyle(status.tone == .failure ? Color.red : .secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
