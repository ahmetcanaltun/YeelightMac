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

@main
struct YeelightMacApp: App {
    @StateObject private var appViewModel = AppViewModel()
    
    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environmentObject(appViewModel)
                .frame(width: 360) // Reduced width slightly for popover style
        } label: {
            Image(systemName: "light.max") // Simple, standard SF Symbol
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
