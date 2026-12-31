import SwiftUI
import WidgetKit

/// Watch face and Smart Stack widget: is Daybook recording, and for how long.
///
/// It costs almost nothing: the app asks for a reload only when recording starts or stops,
/// the timer counts on its own, and otherwise the widget re-reads every 15 minutes just to
/// catch an app that was closed while recording.
@main
struct DaybookWidgets: WidgetBundle {
    var body: some Widget { DaybookStatusWidget() }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let status: SharedStatus
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, status: SharedStatus(recording: true, since: .now.addingTimeInterval(-47 * 60), heartbeat: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : StatusEntry(date: .now, status: SharedStatus.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let entry = StatusEntry(date: .now, status: SharedStatus.load())
        let next = entry.status.recording ? Date.now.addingTimeInterval(15 * 60) : Date.now.addingTimeInterval(6 * 3600)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct DaybookStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DaybookStatus", provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Theme.tint(recording: entry.status.recording && !entry.status.isStale(now: entry.date)).opacity(0.55), .black],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .configurationDisplayName("Daybook")
        .description("Shows whether Daybook is recording, and for how long.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct StatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    private var stale: Bool { entry.status.isStale(now: entry.date) }
    private var recording: Bool { entry.status.recording && !stale }

    var body: some View {
        switch family {
        case .accessoryCircular: circular
        case .accessoryRectangular: rectangular
        case .accessoryInline: inline
        case .accessoryCorner: corner
        default: rectangular
        }
    }

    private var symbol: String { stale ? "exclamationmark.circle.fill" : (recording ? "waveform" : "mic.slash.fill") }
    private var tint: Color { stale ? .yellow : Theme.tint(recording: recording) }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
                if recording, let since = entry.status.since {
                    Text(since, style: .timer)
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.6)
                } else {
                    Text(stale ? "Check" : "Paused").font(.system(size: 10, weight: .medium, design: .rounded))
                }
            }
            .padding(4)
        }
        .widgetAccentable()
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 8, height: 8)
                Text(stale ? "Check Daybook" : (recording ? "Recording" : "Paused"))
                    .font(.system(.headline, design: .rounded))
                    .widgetAccentable()
            }
            if recording, let since = entry.status.since {
                Text(since, style: .timer)
                    .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
            } else {
                Text(stale ? "It may have stopped" : "Tap to start")
                    .font(.system(.footnote, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var inline: some View {
        if recording, let since = entry.status.since {
            Text("\(Image(systemName: "waveform")) \(since, style: .timer)")
        } else {
            Text(stale ? "Check Daybook" : "Daybook paused")
        }
    }

    private var corner: some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(tint)
            .widgetLabel {
                if recording, let since = entry.status.since {
                    Text(since, style: .timer)
                } else {
                    Text(stale ? "Check" : "Paused")
                }
            }
    }
}
