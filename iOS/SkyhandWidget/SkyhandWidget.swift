import SwiftUI
import WidgetKit

/// A tap-to-connect button for the Home Screen and Lock Screen. Opens skyhand://connect,
/// which connects to the last Mac used.
struct Entry: TimelineEntry { let date: Date }

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

/// The app's ivory accent (Theme.accent), kept in step by hand: the widget doesn't share the app's code.
private let ivory = Color(red: 0.925, green: 0.906, blue: 0.867)

struct ConnectWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var body: some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Connect to Mac"))
            .accessibilityHint(Text("Opens Skyhand and connects to your most recent Mac."))
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "desktopcomputer").font(.title3)
            }
        case .accessoryRectangular:
            HStack {
                Image(systemName: "desktopcomputer")
                VStack(alignment: .leading) {
                    Text("Skyhand").font(.headline)
                    Text("Tap to connect").font(.caption)
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "desktopcomputer")
                    .font(.title.weight(.regular))
                    .foregroundStyle(ivory)
                    .widgetAccentable()
                Spacer()
                Text("My Mac").font(.headline)
                Text("Tap to connect").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            // Always on Skyhand's near-black surface, so always light text.
            .environment(\.colorScheme, .dark)
        }
    }
}

struct SkyhandWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SkyhandConnect", provider: Provider()) { _ in
            ConnectWidgetView()
                .containerBackground(for: .widget) { Color(red: 0.086, green: 0.086, blue: 0.094) }
                .widgetURL(URL(string: "skyhand://connect"))
        }
        .configurationDisplayName("Connect to Mac")
        .description("Connect to your most recent Mac in one tap.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

@main
struct SkyhandWidgets: WidgetBundle {
    var body: some Widget {
        SkyhandWidget()
    }
}
