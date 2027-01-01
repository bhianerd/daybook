import SwiftUI
import WidgetKit

/// Watch face and Smart Stack widget: a Daybook button that opens the app. It shows no
/// recording state or timer (Abs's choice), so it never needs to refresh.
@main
struct DaybookWidgets: WidgetBundle {
    var body: some Widget { DaybookLauncherWidget() }
}

struct LauncherEntry: TimelineEntry {
    let date: Date
}

struct LauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> LauncherEntry { LauncherEntry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(LauncherEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        completion(Timeline(entries: [LauncherEntry(date: .now)], policy: .never))
    }
}

struct DaybookLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DaybookStatus", provider: LauncherProvider()) { _ in
            LauncherView()
                .containerBackground(for: .widget) {
                    LinearGradient(colors: [Theme.paused.opacity(0.55), .black], startPoint: .top, endPoint: .bottom)
                }
        }
        .configurationDisplayName("Daybook")
        .description("Opens Daybook.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct LauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "book.pages.fill").font(.system(size: 20, weight: .semibold))
            }
            .widgetAccentable()
        case .accessoryInline:
            Text("\(Image(systemName: "book.pages.fill")) Daybook")
        case .accessoryCorner:
            Image(systemName: "book.pages.fill")
                .font(.system(size: 20, weight: .semibold))
                .widgetLabel("Daybook")
        default:
            HStack(spacing: 6) {
                Image(systemName: "book.pages.fill").font(.system(.title3, design: .rounded))
                Text("Daybook").font(.system(.headline, design: .rounded))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetAccentable()
        }
    }
}
