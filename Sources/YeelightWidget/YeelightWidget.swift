import WidgetKit
import SwiftUI
import AppIntents

struct YeelightEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetBridge.Snapshot
}

struct YeelightProvider: TimelineProvider {
    func placeholder(in context: Context) -> YeelightEntry {
        YeelightEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (YeelightEntry) -> Void) {
        completion(YeelightEntry(date: .now, snapshot: context.isPreview ? .placeholder : WidgetBridge.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<YeelightEntry>) -> Void) {
        let entry = YeelightEntry(date: .now, snapshot: WidgetBridge.read())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(300))))
    }
}

struct LightCommand: AppIntent {
    static var title: LocalizedStringResource = "Control light"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Light") var target: String
    @Parameter(title: "Action") var command: String

    init() {}

    init(_ action: WidgetBridge.Action, target: String) {
        self.target = target
        command = action.rawValue
    }

    func perform() async throws -> some IntentResult {
        // The displayed timeline may still refer to the previous light.
        guard let action = WidgetBridge.Action(rawValue: command),
              WidgetBridge.read().allows(action, target: target) else { return .result() }
        DistributedNotificationCenter.default().post(name: action.notification, object: target)
        return .result()
    }
}

struct LightTile: View {
    let light: WidgetBridge.Snapshot
    let wide: Bool
    @Environment(\.widgetRenderingMode) private var mode

    private var lit: Bool { light.isConnected && light.isOn }
    private var level: Bool { lit && light.supportsBrightness }
    private var amber: Color {
        mode == .fullColor ? Color(red: 0.97, green: 0.64, blue: 0.2) : .primary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Group {
                    if light.isLightBar {
                        Image("MonitorLight").renderingMode(.template)
                            .resizable().scaledToFit().frame(width: 23, height: 23)
                    } else {
                        Image(systemName: light.isConnected ? "lightbulb.fill" : "lightbulb.slash")
                    }
                }
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(lit ? amber : .secondary)
                    .widgetAccentable()
                    .accessibilityHidden(true)
                if wide { name }
                Spacer(minLength: 0)
                if light.isConnected {
                    control(.toggle, symbol: "power", label: lit ? "Turn off" : "Turn on")
                } else {
                    Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                }
            }
            .frame(height: 32)
            Spacer(minLength: 0)
            if !wide { name }
            HStack(spacing: 8) {
                if level {
                    Text(Double(min(100, max(1, light.brightness))) / 100, format: .percent)
                        .font(.system(size: wide ? 36 : 29, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                } else if light.isConnected {
                    Text(lit ? "On" : "Off").font(.title2.weight(.semibold))
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        if wide { Text("Offline").font(.headline) }
                        Text("Open YeelightMac").font(.callout.weight(.medium))
                    }
                }
                Spacer(minLength: 0)
                if wide && level {
                    control(.dimmer, symbol: "minus", label: "Dim by 10%")
                    control(.brighter, symbol: "plus", label: "Brighten by 10%")
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            if level {
                Capsule()
                    .fill(.primary.opacity(0.12))
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(LinearGradient(colors: [amber, mode == .fullColor ? .orange : amber],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(5, proxy.size.width * CGFloat(min(100, max(1, light.brightness))) / 100))
                                .widgetAccentable()
                        }
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var name: some View {
        Text(verbatim: light.deviceName)
            .font(.system(size: wide ? 14 : 12, weight: .medium))
            .lineLimit(wide ? 1 : 2)
            .minimumScaleFactor(0.82)
            .foregroundStyle(.secondary)
    }

    private func control(_ action: WidgetBridge.Action, symbol: String, label: LocalizedStringKey) -> some View {
        let highlighted = action == .toggle && lit
        return Button(intent: LightCommand(action, target: light.deviceID)) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(highlighted && mode == .fullColor ? Color.black : Color.primary)
                .frame(width: 32, height: 32)
                .background(highlighted && mode == .fullColor ? amber : Color.primary.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .disabled(!light.allows(action, target: light.deviceID))
    }
}

struct YeelightWidgetEntryView: View {
    let entry: YeelightEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let light = entry.snapshot
        LightTile(light: light, wide: family == .systemMedium)
            .containerBackground(for: .widget) {
                ZStack {
                    Color.clear.background(.fill.tertiary)
                    if light.isConnected && light.isOn {
                        LinearGradient(colors: [.orange.opacity(0.19), .clear, .pink.opacity(0.06)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
            }
    }
}

@main
struct YeelightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetBridge.kind, provider: YeelightProvider()) { entry in
            YeelightWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("YeelightMac")
        .description("Control your selected light while YeelightMac is running.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#Preview(as: .systemSmall) {
    YeelightWidget()
} timeline: {
    YeelightEntry(date: .now, snapshot: .placeholder)
    YeelightEntry(date: .now, snapshot: .offline)
}

#Preview(as: .systemMedium) {
    YeelightWidget()
} timeline: {
    YeelightEntry(date: .now, snapshot: .placeholder)
    YeelightEntry(date: .now, snapshot: .offline)
}
