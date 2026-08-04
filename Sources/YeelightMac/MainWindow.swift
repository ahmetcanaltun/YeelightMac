//
//  MainWindow.swift
//  YeelightMac
//

import SwiftUI
import YeelightKit

/// The desktop window.
///
/// It shows the same panel as the menu bar, at the same width. There used to be
/// a wider window with five tabs and a separate setting deciding which of them
/// the popover was allowed to show; two surfaces that can disagree about what
/// the app is means every feature has to be placed twice.
struct MainWindowView: View {
    var body: some View {
        PanelView()
    }
}

// MARK: - Devices

/// The device list, as a sub-page of the panel.
struct DevicesPage: View {
    @EnvironmentObject var vm: AppViewModel
    @State private var manualIP = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(vm.devices) { device in
                        DeviceRow(device: device, isSelected: vm.selectedDevice?.id == device.id)
                            .contentShape(Rectangle())
                            .onTapGesture { vm.select(device) }
                            .contextMenu {
                                Button(role: .destructive) { vm.remove(device) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        Divider()
                    }
                }
                .padding(.horizontal, Theme.Space.large)
            }

            Divider()

            VStack(spacing: Theme.Space.small) {
                HStack(spacing: Theme.Space.small) {
                    TextField("IP Address", text: $manualIP)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Manual IP address")
                    Button("Add") {
                        vm.connectManually(to: manualIP)
                        manualIP = ""
                    }
                    .disabled(manualIP.isEmpty)
                }
                HStack {
                    Text("A light discovery cannot reach can be added by its address.")
                        .role(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Theme.Space.small)
                    Button("Rescan") { vm.rescan() }
                        .controlSize(.small)
                }
            }
            .padding(Theme.Space.large)
        }
    }
}

/// One device, with what it actually told us about itself.
///
/// The advertised `support` list decides every capability question in the app,
/// so having it on screen is what makes "does this device support X" answerable
/// without a packet trace.
private struct DeviceRow: View {
    let device: YeelightDevice
    let isSelected: Bool
    @State private var showsCapabilities = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            HStack(spacing: Theme.Space.small) {
                Image(systemName: device.symbolName)
                    .role(.body, tint: .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.title).role(.body)
                    // The model code stays here: it is the string worth quoting
                    // when something does not work, and a product name is not.
                    Text(subtitle).role(.caption)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                        .accessibilityLabel("Selected")
                }
                Button {
                    showsCapabilities.toggle()
                } label: {
                    Image(systemName: showsCapabilities ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show capabilities")
            }

            if showsCapabilities {
                capabilities
            }
        }
        .padding(.vertical, Theme.Space.medium)
    }

    private var subtitle: String {
        [device.host, device.model, device.firmwareVersion.map { "fw \($0)" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var capabilities: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            summaryRow("Background light", device.hasBackgroundLight)
            summaryRow("Colour", device.colorMethod != nil,
                       detail: device.colorMethod?.rawValue)
            summaryRow("Scenes", device.supports(.setScene))
            summaryRow("Music mode", device.supports(.setMusic))

            if device.support.isEmpty {
                Text("Added by hand, so it advertised nothing. Every method is assumed to work.")
                    .role(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                SectionLabel("ADVERTISED METHODS (\(device.support.count))")
                    .padding(.top, Theme.Space.tight)
                Text(device.support.sorted().joined(separator: ", "))
                    .role(.data)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Space.small)
        .background(Theme.Fill.plain)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))
    }

    private func summaryRow(_ label: LocalizedStringKey, _ available: Bool,
                            detail: String? = nil) -> some View {
        HStack(spacing: Theme.Space.small) {
            Image(systemName: available ? "checkmark.circle" : "minus.circle")
                .role(.caption, tint: available ? .green : .secondary)
            Text(label).role(.caption, tint: .primary)
            if let detail {
                Text(detail).role(.data)
            }
        }
    }
}

// MARK: - Log

struct LogPage: View {
    @EnvironmentObject var vm: AppViewModel

    var body: some View {
        if let controller = vm.controller {
            LogContent(controller: controller)
        } else {
            PanelMessage {
                Text("No device selected").role(.body)
                Text("Pick a light to see its log.").role(.caption)
            }
        }
    }
}

/// Split out so it can hold an `@ObservedObject`: `logs` lives on the controller,
/// and a view observing only `AppViewModel` would never see a line appear.
private struct LogContent: View {
    @ObservedObject var controller: LightController

    var body: some View {
        ScrollView {
            Text(controller.logs.isEmpty
                 ? String(localized: "No log entries yet.")
                 : controller.logs.joined(separator: "\n"))
                .role(.data)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(Theme.Space.medium)
        }
    }
}
