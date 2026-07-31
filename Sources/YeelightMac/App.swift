//
//  App.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import SwiftUI

/// Identifier for the main desktop window, shared between the scene declaration
/// and the views that open it via `openWindow`. Settings are a tab of this
/// window rather than a window of their own.
enum MainWindow {
    static let id = "main"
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
    @StateObject private var popoverSettings = PopoverSettings()
    @StateObject private var router = WindowRouter()

    var body: some Scene {
        // The desktop window is the full surface; the popover is the quick one.
        Window("YeelightMac", id: MainWindow.id) {
            MainWindowView()
                .environmentObject(appViewModel)
                .environmentObject(popoverSettings)
                .environmentObject(router)
        }
        .commands {
            CommandGroup(replacing: .newItem) {} // nothing to create
        }

        MenuBarExtra {
            PopoverView()
                .environmentObject(appViewModel)
                .environmentObject(popoverSettings)
                .environmentObject(router)
        } label: {
            MenuBarLabel(controller: appViewModel.controller)
        }
        .menuBarExtraStyle(.window)
    }
}
