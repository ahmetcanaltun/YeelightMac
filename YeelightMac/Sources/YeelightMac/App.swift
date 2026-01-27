//
//  App.swift
//  YeelightMac
//
//  Created by YeelightMac on 2024.
//

import SwiftUI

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
        
        Window("Settings", id: "settings") {
            SettingsView()
                .environmentObject(appViewModel)
        }
        .commands {
            CommandGroup(replacing: .newItem) {} // Disable New
        }
    }
}
