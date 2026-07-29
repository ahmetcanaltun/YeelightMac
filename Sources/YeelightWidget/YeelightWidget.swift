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
        YeelightEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (YeelightEntry) -> Void) {
        // The gallery preview should look alive rather than showing a disconnected light.
        let snapshot = context.isPreview ? .placeholder : WidgetBridge.read()
        completion(YeelightEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<YeelightEntry>) -> Void) {
        let entry = YeelightEntry(date: Date(), snapshot: WidgetBridge.read())
        // The app reloads the timeline whenever state actually changes; this is
        // only a backstop in case the app is not running.
        let timeline = Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(300)))
        completion(timeline)
    }
}

// MARK: - Timeline Entry

struct YeelightEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetBridge.Snapshot

    var isOn: Bool { snapshot.isOn }
    var brightness: Int { snapshot.brightness }
    var deviceName: String { snapshot.deviceName }
    var isConnected: Bool { snapshot.isConnected }
}

// MARK: - App Intents

struct ToggleLightIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Light"
    static var description = IntentDescription("Toggle the Yeelight on or off")

    func perform() async throws -> some IntentResult {
        // Optimistically flip the shared state so the widget redraws immediately,
        // then ask the app to actually talk to the light. If the app is not
        // running nothing happens on the device and the next timeline refresh
        // will show the real state again.
        let current = WidgetBridge.read()
        WidgetBridge.write(isOn: !current.isOn,
                           brightness: current.brightness,
                           deviceName: current.deviceName,
                           isConnected: current.isConnected)

        DistributedNotificationCenter.default().post(name: WidgetBridge.Notification.toggle,
                                                     object: nil)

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
        let current = WidgetBridge.read()
        WidgetBridge.write(isOn: current.isOn,
                           brightness: brightness,
                           deviceName: current.deviceName,
                           isConnected: current.isConnected)

        DistributedNotificationCenter.default().post(
            name: WidgetBridge.Notification.setBrightness,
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
        VStack(spacing: 10) {
            // Tapping the bulb toggles the light through the app.
            Button(intent: ToggleLightIntent()) {
                Image(systemName: entry.isOn ? "lightbulb.fill" : "lightbulb")
                    .font(.system(size: 34))
                    .foregroundColor(entry.isOn ? .yellow : .gray)
            }
            .buttonStyle(.plain)
            .disabled(!entry.isConnected)

            Text(entry.isOn ? "On" : "Off")
                .font(.caption)
                .foregroundColor(.secondary)

            if entry.isOn {
                Text("\(entry.brightness)%")
                    .font(.title3.bold())
            }

            if !entry.isConnected {
                Text("Disconnected")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var mediumWidget: some View {
        HStack(spacing: 20) {
            // Status
            VStack(spacing: 8) {
                Button(intent: ToggleLightIntent()) {
                    Image(systemName: entry.isOn ? "lightbulb.fill" : "lightbulb")
                        .font(.system(size: 40))
                        .foregroundColor(entry.isOn ? .yellow : .gray)
                }
                .buttonStyle(.plain)
                .disabled(!entry.isConnected)

                Text(entry.deviceName)
                    .font(.headline)
                    .lineLimit(1)
            }

            Divider()

            // Controls
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Power")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(entry.isConnected ? (entry.isOn ? "On" : "Off") : "Disconnected")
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
    YeelightEntry(date: .now, snapshot: .init(isOn: true, brightness: 80, deviceName: "Yeelight", isConnected: true))
    YeelightEntry(date: .now, snapshot: .init(isOn: false, brightness: 50, deviceName: "Yeelight", isConnected: true))
}

#Preview(as: .systemMedium) {
    YeelightWidget()
} timeline: {
    YeelightEntry(date: .now, snapshot: .init(isOn: true, brightness: 80, deviceName: "Yeelight", isConnected: true))
}
