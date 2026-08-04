//
//  SettingsView.swift
//  YeelightMac
//

import SwiftUI

/// Preferences, as a sub-page of the panel.
///
/// Three switches, each with a line saying what it costs. Devices are not here:
/// they have their own page, and two lists of the same thing is one too many.
struct SettingsPage: View {
    @EnvironmentObject var settings: AppSettings

    /// Set once the language has been changed, so the offer to relaunch appears
    /// only when there is something to see.
    @State private var languageChanged = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.large) {
                language

                setting("Open at login",
                        note: "Start the app with the Mac, so the light is controllable before you go looking for it.",
                        isOn: $settings.launchAtLogin)

                if let error = settings.launchAtLoginError {
                    ErrorBanner(message: error)
                }

                daylight

                setting("Follow the Mac to sleep",
                        note: "Switch the light off when the screens sleep, and back on when they wake. Only what was on comes back on.",
                        isOn: $settings.followSleep)

                setting("Connect on launch",
                        note: "Reconnect to the light you used last. Without this the app waits until you pick one.",
                        isOn: $settings.connectOnLaunch)

                setting("Keep effects running",
                        note: "Effects generated here keep playing after the panel closes. Effects handed to the light itself always do — they outlive the app.",
                        isOn: $settings.keepEffectsWhenPanelCloses)
            }
            .padding(Theme.Space.large)
        }
        .onAppear { settings.refreshLaunchAtLogin() }
    }

    private var language: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(spacing: Theme.Space.small) {
                Text("Language").role(.body)
                Spacer(minLength: 0)
                Picker("", selection: Binding(
                    get: { settings.language },
                    set: { settings.language = $0; languageChanged = true }
                )) {
                    ForEach(AppSettings.Language.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            if languageChanged {
                // The bundle picks its strings at launch, so the honest offer is
                // to launch again rather than to pretend this took effect.
                HStack(spacing: Theme.Space.small) {
                    Text("Takes effect after a restart.").role(.caption)
                    Button("Restart now") { settings.relaunch() }
                        .controlSize(.small)
                }
            } else {
                Text("English and Turkish are both complete. Following the Mac is the default.")
                    .role(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The daylight ramp: a switch, the two hours it is anchored to, and what
    /// the light would be right now — which is the only way to tell whether the
    /// hours are set the way you meant.
    private var daylight: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            setting("Follow the time of day",
                    note: "Cooler through the day, warmer towards the evening, and correct the first time the light comes on each day. Anything else driving the colour wins.",
                    isOn: $settings.followDaylight)

            if settings.followDaylight {
                HStack(spacing: Theme.Space.small) {
                    hourPicker("Coolest at", hour: Binding(
                        get: { settings.daylight.dayHour },
                        set: { settings.daylight.dayHour = $0 }))
                    hourPicker("Warmest at", hour: Binding(
                        get: { settings.daylight.nightHour },
                        set: { settings.daylight.nightHour = $0 }))
                }
                .padding(.top, Theme.Space.tight)

                Text("Right now: \(settings.daylight.kelvin(at: Date())) K")
                    .role(.caption)
            }
        }
    }

    private func hourPicker(_ label: LocalizedStringKey, hour: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).role(.caption)
            Picker("", selection: hour) {
                ForEach(0..<24, id: \.self) { value in
                    // Not a formatted time: this is an hour of the day, and a
                    // locale's date format would put a date around it.
                    Text(verbatim: String(format: "%02d:00", value)).tag(Double(value))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
    }

    private func setting(_ title: LocalizedStringKey,
                         note: LocalizedStringKey,
                         isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            Toggle(isOn: isOn) {
                Text(title).role(.body)
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Text(note)
                .role(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
