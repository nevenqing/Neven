import SwiftUI
import WidgetKit

@main
struct WatchVoiceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "suishou.watch.record", provider: VoiceWidgetProvider()) { _ in
            VoiceWidgetLabel()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("括号清单，打开录音")
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("括号清单 录音")
        .description("选择单次录音或全天录音。")
        .supportedFamilies([.accessoryCircular, .accessoryInline, .accessoryRectangular, .accessoryCorner])
    }
}

private struct VoiceWidgetEntry: TimelineEntry { let date: Date }

private struct VoiceWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> VoiceWidgetEntry { .init(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (VoiceWidgetEntry) -> Void) {
        completion(placeholder(in: context))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<VoiceWidgetEntry>) -> Void) {
        completion(.init(entries: [placeholder(in: context)], policy: .never))
    }
}

private struct VoiceWidgetLabel: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var rendering

    // Use the blue stroke on full-color faces and the same silhouette for tinted faces.
    private func signature(_ width: CGFloat) -> some View {
        Group {
            if rendering == .fullColor {
                Image("BracketSignature").renderingMode(.original).resizable()
            } else {
                Image("BracketMonogram").renderingMode(.template).resizable().widgetAccentable()
            }
        }
        .scaledToFit().frame(width: width, height: width)
        .accessibilityHidden(true)
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("括号清单 录音", image: "BracketMonogram")
        case .accessoryRectangular:
            HStack(spacing: 8) {
                signature(26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("括号清单").font(.headline)
                    Text("打开录音").font(.caption2).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryCorner:
            signature(20).widgetLabel("括号清单 录音")
        default:
            ZStack {
                AccessoryWidgetBackground()
                GeometryReader { bounds in
                    let side = min(bounds.size.width, bounds.size.height)
                    signature(side * 0.64).position(x: bounds.size.width / 2, y: bounds.size.height / 2)
                }
            }
        }
    }
}
