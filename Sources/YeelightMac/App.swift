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
    @Environment(\.openWindow) private var openWindow

    /// Whether this launch has already dealt with the window question.
    ///
    /// The label appears again every time the icon is redrawn, and each of
    /// those is not a new launch.
    @MainActor private static var hasCheckedForAWindow = false

    var body: some View {
        Group {
            if let controller {
                ConnectedMenuBarLabel(controller: controller)
            } else {
                Image(systemName: "lightbulb.slash")
                    .accessibilityLabel("No light connected")
            }
        }
        // The label is the one view that exists on every launch, which is why
        // this lives here rather than in the window it opens.
        .onAppear(perform: openWindowIfNothingWasRestored)
    }

    /// A `Window` scene is *restored*, not opened: macOS remembers whether it
    /// was on screen at quit, so an app last quit from the menu bar comes back
    /// with a Dock icon, a menu bar item and no window — which is
    /// indistinguishable from an app that failed to start.
    private func openWindowIfNothingWasRestored() {
        guard !Self.hasCheckedForAWindow else { return }
        Self.hasCheckedForAWindow = true

        // Deferred by one turn: at the moment this first appears, a window that
        // *is* being restored has not been placed yet, and opening against that
        // gap produces a second one.
        DispatchQueue.main.async {
            let restored = NSApp.windows.contains {
                $0.isVisible && $0.styleMask.contains(.titled)
            }
            guard !restored else { return }
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: MainWindow.id)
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

/// Keeps the window reachable.
///
/// A `Window` scene is restored rather than opened: macOS remembers whether it
/// was on screen at quit, so an app quit from the menu bar comes back with a
/// Dock icon, a menu bar item, and no window at all — which looks exactly like
/// an app that failed to start. Clicking the Dock icon has to bring it back
/// too, which is what `applicationShouldHandleReopen` is for.
private final class AppDelegate: NSObject, NSApplicationDelegate {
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

    var body: some Scene {
        // Both scenes are the same panel. The window exists for people who would
        // rather not hold a popover open, not because it can do more.
        Window("YeelightMac", id: MainWindow.id) {
            MainWindowView()
                .environmentObject(appViewModel)
                .environmentObject(settings)
                .environmentObject(router)
                .environmentObject(presets)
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
        } label: {
            // The label is the one view that always exists, so it is where the
            // window gets opened from on a launch that restored none.
            MenuBarLabel(controller: appViewModel.controller)
        }
        .menuBarExtraStyle(.window)
    }

}
