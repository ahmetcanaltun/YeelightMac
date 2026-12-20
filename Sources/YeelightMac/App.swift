//
//  App.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import SwiftUI

/// Identifier for the main desktop window, shared between the scene declaration
/// and the views that open it via `openWindow`. Settings are a page of this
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
    @StateObject private var router = WindowRouter()
    @StateObject private var presets = PresetStore()
    @StateObject private var layout = PanelLayout()
    @StateObject private var ledger = EffectLedger()

    var body: some Scene {
        // Two surfaces with different jobs: the window has everything, a page
        // per subject; the popover has what is done daily, one press or one
        // drag each.
        Window("YeelightMac", id: MainWindow.id) {
            MainWindowView()
                .environmentObject(appViewModel)
                .environmentObject(settings)
                .environmentObject(router)
                .environmentObject(presets)
                .environmentObject(layout)
                .environmentObject(ledger)
        }
        .defaultSize(width: 860, height: 600)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            PageCommands(router: router)
        }

        MenuBarExtra {
            PopoverView()
                .environmentObject(appViewModel)
                .environmentObject(settings)
                .environmentObject(router)
                .environmentObject(presets)
                .environmentObject(layout)
                .environmentObject(ledger)
        } label: {
            MenuBarLabel(controller: appViewModel.controller)
        }
        .menuBarExtraStyle(.window)
    }

}

private struct PageCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    let router: WindowRouter

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { show(.settings) }
                .keyboardShortcut(",")
        }
        CommandGroup(after: .sidebar) {
            ForEach(Array(WindowPage.allCases.enumerated()), id: \.element) { index, page in
                Button(page.title) { show(page) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
        }
    }

    private func show(_ page: WindowPage) {
        router.page = page
        openWindow(id: MainWindow.id)
    }
}
