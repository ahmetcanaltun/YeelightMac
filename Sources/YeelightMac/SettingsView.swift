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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.large) {
                setting("Open at login",
                        note: "Start the app with the Mac, so the light is controllable before you go looking for it.",
                        isOn: $settings.launchAtLogin)

                if let error = settings.launchAtLoginError {
                    ErrorBanner(message: error)
                }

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
