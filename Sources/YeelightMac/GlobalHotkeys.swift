//
//  GlobalHotkeys.swift
//  YeelightMac
//

import AppKit
import ApplicationServices

/// Four keyboard shortcuts that reach the light from anywhere, not only while
/// the panel is open: toggle power, step brightness, replay the last effect.
///
/// Fixed rather than user-remappable — a recorder UI is more than this round
/// asked for. All four use the same three-modifier chord, which nothing else
/// on the system claims, so there is nothing to collide with.
///
/// Two monitors rather than one: the global monitor only fires while some
/// other app is key, and the local one only while this app is, so both are
/// needed for the shortcut to work regardless of what has focus.
///
/// The global half needs Accessibility permission. Without it macOS installs
/// the monitor anyway and simply never calls it — no error, no prompt — which
/// is indistinguishable from the feature being broken. So trust is checked,
/// and while it is missing the global monitor is retried until it is granted.
@MainActor
final class GlobalHotkeys {

    private static let chord: NSEvent.ModifierFlags = [.control, .option, .command]

    /// The modifiers a person actually holds. Arrow keys also carry `.function`
    /// and `.numericPad`, so comparing against the whole device-independent
    /// mask made ⌃⌥⌘↑ and ⌃⌥⌘↓ never match.
    private static let heldModifiers: NSEvent.ModifierFlags = [.control, .option, .command, .shift]

    /// Whether macOS lets this app see keystrokes meant for other apps.
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system's own prompt pointing at Privacy & Security. Only
    /// shows anything the first time; after a refusal it is Settings or nothing.
    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private var global: Any?
    private var local: Any?
    private var trustPoll: Timer?
    private let handle: (NSEvent) -> Bool

    init(onTogglePower: @escaping () -> Void,
         onBrightnessUp: @escaping () -> Void,
         onBrightnessDown: @escaping () -> Void,
         onReplayLastEffect: @escaping () -> Void) {
        handle = { event in
            guard event.modifierFlags.intersection(Self.heldModifiers) == Self.chord else {
                return false
            }
            switch event.specialKey {
            case .some(.upArrow): onBrightnessUp(); return true
            case .some(.downArrow): onBrightnessDown(); return true
            default: break
            }
            // Held down, a toggle would flip the light on and off at the key
            // repeat rate. The repeat is still swallowed, so it does not reach
            // whatever has focus either.
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "l": if !event.isARepeat { onTogglePower() }
            case "e": if !event.isARepeat { onReplayLastEffect() }
            default: return false
            }
            return true
        }

        // The local monitor must hand back events it did not use, or every
        // other keystroke typed into this app's own window stops working.
        let handle = self.handle
        local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }

        if Self.isTrusted {
            installGlobalMonitor()
        } else {
            Self.requestTrust()
            waitForTrust()
        }
    }

    deinit {
        trustPoll?.invalidate()
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
    }

    private func installGlobalMonitor() {
        let handle = self.handle
        global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            _ = handle(event)
        }
    }

    /// A monitor added before trust was granted stays deaf after it is, so the
    /// global one is only installed once the permission is actually there.
    /// Polled because the system sends no notification when it changes.
    private func waitForTrust() {
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard Self.isTrusted else { return }
                timer.invalidate()
                self?.trustPoll = nil
                self?.installGlobalMonitor()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustPoll = timer
    }
}
