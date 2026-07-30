//
//  App.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import SwiftUI

/// Identifier for the settings window, shared between the scene declaration
/// and the views that open it via `openWindow`.
enum SettingsWindow {
    static let id = "settings"
}

/// The menu bar icon, which reflects the light rather than sitting on one
/// symbol forever.
///
/// Split in two because the state lives in a nested `ObservableObject`: the app
/// only republishes when the *controller* changes, so the icon has to observe
/// the controller itself to notice the light being switched on and off.
private struct MenuBarLabel: View {
    let controller: LightController?

    var body: some View {
        if let controller {
            ConnectedMenuBarLabel(controller: controller)
        } else {
            Image(systemName: "lightbulb.slash")
                .accessibilityLabel("No light connected")
        }
    }
}

private struct ConnectedMenuBarLabel: View {
    @ObservedObject var controller: LightController

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel(accessibilityLabel)
    }

    private var symbol: String {
        guard controller.status == .connected else { return "lightbulb.slash" }
        return controller.state.isOn ? "lightbulb.fill" : "lightbulb"
    }

    private var accessibilityLabel: LocalizedStringKey {
        guard controller.status == .connected else { return "Light offline" }
        return controller.state.isOn ? "Light on" : "Light off"
    }
}

@main
struct YeelightMacApp: App {
    @StateObject private var appViewModel = AppViewModel()
    
    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(appViewModel)
                .frame(width: 360) // Reduced width slightly for popover style
        } label: {
            MenuBarLabel(controller: appViewModel.controller)
        }
        .menuBarExtraStyle(.window)
        
        Window("Settings", id: SettingsWindow.id) {
            SettingsView()
                .environmentObject(appViewModel)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {} // Disable New
        }
    }
}
