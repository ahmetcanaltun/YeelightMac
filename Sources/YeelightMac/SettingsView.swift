//
//  SettingsView.swift
//  YeelightMac
//

import SwiftUI

/// Preferences, as a tab of the main window rather than a window of its own.
///
/// Devices are not here — they have their own tab, and two lists of the same
/// thing is one too many.
struct SettingsTab: View {
    @EnvironmentObject var settings: PopoverSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Menu bar popover")
                    .font(.headline)
                Text("Choose what the popover shows. This window always shows everything, and a section your device does not support stays hidden either way.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            List {
                ForEach(ControlSection.allCases) { section in
                    Toggle(isOn: settings.binding(for: section)) {
                        Label(section.title, systemImage: section.icon)
                    }
                    .toggleStyle(.switch)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
