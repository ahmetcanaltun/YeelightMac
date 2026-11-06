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

/// Watches only the two values the icon shows, not the whole controller.
///
/// Every redraw of a status item is re-snapshotted by AppKit for the menu bar
/// on each display. Observing the controller meant that happened for every
/// change to anything — five times a second while an effect or screen matching
/// ran, for an icon that had not changed.
private struct ConnectedMenuBarLabel: View {
    let controller: LightController

    @State private var isConnected = false
    @State private var isOn = false

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel(accessibilityLabel)
            .onReceive(controller.$status.map { $0 == .connected }.removeDuplicates()) {
                isConnected = $0
            }
            .onReceive(controller.$state.map(\.isOn).removeDuplicates()) {
                isOn = $0
            }
    }

    private var symbol: String {
        guard isConnected else { return "lightbulb.slash" }
        return isOn ? "lightbulb.fill" : "lightbulb"
    }

    private var accessibilityLabel: LocalizedStringKey {
        guard isConnected else { return "Light offline" }
        return isOn ? "Light on" : "Light off"
    }
}

/// Keeps the window reachable.
///
/// A `Window` scene is restored rather than opened: macOS remembers whether it
/// was on screen at quit, so an app quit from the menu bar comes back with a
/// Dock icon, a menu bar item, and no window at all — which looks exactly like
/// an app that failed to start. Clicking the Dock icon has to bring it back
/// too, which is what `applicationShouldHandleReopen` is for.
private final class AppDelegate: NSObject, NSApplicationDelegate {

    override init() {
        super.init()
        // Turns off state restoration for this app, which is what decides
        // whether the window comes back. Left on, a launch after quitting with
        // the window closed produces no window at all and the scene never gets
        // built; off, the scene is created every launch, which is the behaviour
        // an app with a Dock icon is expected to have. Registered rather than
        // set, so anyone who has an opinion in their own defaults keeps it.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows: Bool) -> Bool {
        true
    }
}

@main
struct YeelightMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var appViewModel = AppViewModel()
    @StateObject private var settings = AppSettings.shared
    @StateObject private var router = PanelRouter()
    @StateObject private var presets = PresetStore()
    @StateObject private var layout = PanelLayout()

    var body: some Scene {
        // Both scenes are the same panel. The window exists for people who would
        // rather not hold a popover open, not because it can do more.
        Window("YeelightMac", id: MainWindow.id) {
            MainWindowView()
                .environmentObject(appViewModel)
                .environmentObject(settings)
                .environmentObject(router)
                .environmentObject(presets)
                .environmentObject(layout)
        }
        // The panel has one width and sizes its own height, so a resizable
        // window would only ever be a panel with empty space beside it.
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {} // nothing to create
        }

        MenuBarExtra {
            PanelView(isPopover: true)
                .environmentObject(appViewModel)
                .environmentObject(settings)
                .environmentObject(router)
                .environmentObject(presets)
                .environmentObject(layout)
        } label: {
            MenuBarLabel(controller: appViewModel.controller)
        }
        .menuBarExtraStyle(.window)
    }

}
