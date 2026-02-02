//
//  YeelightWidget.swift
//  YeelightWidget
//

import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Timeline Provider

struct YeelightProvider: TimelineProvider {
    func placeholder(in context: Context) -> YeelightEntry {
        YeelightEntry(date: Date(), isOn: true, brightness: 80)
    }

    func getSnapshot(in context: Context, completion: @escaping (YeelightEntry) -> Void) {
        let entry = YeelightEntry(date: Date(), isOn: true, brightness: 80)
        completion(entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<YeelightEntry>) -> Void) {
        // Read state from shared UserDefaults (App Group)
        let defaults = UserDefaults(suiteName: "group.com.ahmetaltun.yeelightmac")
        let isOn = defaults?.bool(forKey: "widget.power") ?? false
        let brightness = defaults?.integer(forKey: "widget.brightness") ?? 50

        let entry = YeelightEntry(date: Date(), isOn: isOn, brightness: brightness)
        let timeline = Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60)))
        completion(timeline)
    }
}

// MARK: - Timeline Entry

struct YeelightEntry: TimelineEntry {
    let date: Date
    let isOn: Bool
    let brightness: Int
}

// MARK: - App Intents

struct ToggleLightIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Light"
    static var description = IntentDescription("Toggle the Yeelight on or off")

    func perform() async throws -> some IntentResult {
        let defaults = UserDefaults(suiteName: "group.com.ahmetaltun.yeelightmac")
        let currentState = defaults?.bool(forKey: "widget.power") ?? false
        defaults?.set(!currentState, forKey: "widget.power")
        defaults?.set(true, forKey: "widget.pendingAction")

        // Trigger app to perform the action
        DistributedNotificationCenter.default().post(
            name: NSNotification.Name("com.ahmetaltun.yeelightmac.toggleLight"),
            object: nil
        )

        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct SetBrightnessIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Brightness"
    static var description = IntentDescription("Set the brightness level")

    @Parameter(title: "Brightness", default: 50)
    var brightness: Int

    func perform() async throws -> some IntentResult {
        let defaults = UserDefaults(suiteName: "group.com.ahmetaltun.yeelightmac")
        defaults?.set(brightness, forKey: "widget.brightness")
        defaults?.set(true, forKey: "widget.pendingAction")

        DistributedNotificationCenter.default().post(
            name: NSNotification.Name("com.ahmetaltun.yeelightmac.setBrightness"),
            object: nil,
            userInfo: ["brightness": brightness]
        )

        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

// MARK: - Widget Views

struct YeelightWidgetEntryView: View {
    var entry: YeelightProvider.Entry
    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .systemSmall:
            smallWidget
        case .systemMedium:
            mediumWidget
        default:
            smallWidget
        }
    }

    private var smallWidget: some View {
        VStack(spacing: 12) {
            Image(systemName: entry.isOn ? "lightbulb.fill" : "lightbulb")
                .font(.system(size: 36))
                .foregroundColor(entry.isOn ? .yellow : .gray)

            Text(entry.isOn ? "On" : "Off")
                .font(.caption)
                .foregroundColor(.secondary)

            if entry.isOn {
                Text("\(entry.brightness)%")
                    .font(.title3.bold())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var mediumWidget: some View {
        HStack(spacing: 20) {
            // Status
            VStack(spacing: 8) {
                Image(systemName: entry.isOn ? "lightbulb.fill" : "lightbulb")
                    .font(.system(size: 40))
                    .foregroundColor(entry.isOn ? .yellow : .gray)

                Text("Yeelight")
                    .font(.headline)
            }

            Divider()

            // Controls
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Power")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(entry.isOn ? "On" : "Off")
                        .bold()
                }

                if entry.isOn {
                    HStack {
                        Text("Brightness")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("\(entry.brightness)%")
                            .bold()
                    }

                    // Brightness bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.gray.opacity(0.3))
                                .frame(height: 8)

                            Capsule()
                                .fill(Color.yellow)
                                .frame(width: geo.size.width * CGFloat(entry.brightness) / 100, height: 8)
                        }
                    }
                    .frame(height: 8)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding()
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

// MARK: - Widget Configuration

struct YeelightWidget: Widget {
    let kind: String = "YeelightWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: YeelightProvider()) { entry in
            YeelightWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Yeelight Control")
        .description("Quick access to your Yeelight Monitor Light Bar")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Widget Bundle

@main
struct YeelightWidgetBundle: WidgetBundle {
    var body: some Widget {
        YeelightWidget()
    }
}

// MARK: - Preview

#Preview(as: .systemSmall) {
    YeelightWidget()
} timeline: {
    YeelightEntry(date: .now, isOn: true, brightness: 80)
    YeelightEntry(date: .now, isOn: false, brightness: 50)
}

#Preview(as: .systemMedium) {
    YeelightWidget()
} timeline: {
    YeelightEntry(date: .now, isOn: true, brightness: 80)
}
