//
//  LightActions.swift
//  YeelightMac
//
//  What a press on a scene or an effect does, said once for both surfaces.
//

import SwiftUI
import YeelightKit

/// Which of the light's own colour flows was last asked for, per device.
///
/// A flow runs on the device, and the device says only *that* one is running,
/// not which. Kept outside any one view so the popover and the window agree:
/// a chip in one must be able to stop what the other started.
@MainActor
final class EffectLedger: ObservableObject {
    @Published private var flows: [String: DeviceEffect] = [:]

    func flow(for device: YeelightDevice) -> DeviceEffect? { flows[device.id] }

    func record(_ effect: DeviceEffect, for device: YeelightDevice) {
        flows[device.id] = effect
    }

    func forget(_ device: YeelightDevice) {
        guard flows[device.id] != nil else { return }
        flows[device.id] = nil
    }
}

/// The actions behind a scene card, a favourite chip and an effect tile.
///
/// The popover and the window used to each decide what pressing one of these
/// meant, and drifted: one stopped screen matching first, the other let the
/// stream carry on painting over the scene it had just applied. Everything
/// that starts something goes through here instead.
@MainActor
enum LightActions {

    /// A scene owns the whole light, so whatever the app is streaming to it —
    /// the screen or a live pattern — is stopped first. `LightController.apply`
    /// already ends a colour flow.
    static func apply(_ preset: Preset, on controller: LightController, ledger: EffectLedger) {
        if controller.ambient.isRunning { controller.ambient.stop() }
        ledger.forget(controller.device)
        controller.apply(preset)
    }

    /// Starts one of the light's own flows, or stops it if it is the one
    /// already running. Screen matching and live patterns write the same
    /// colours, so they are stopped before the flow is handed over.
    static func toggle(_ effect: DeviceEffect, on controller: LightController, ledger: EffectLedger) {
        if isPlaying(effect, on: controller, ledger: ledger) {
            stopFlow(on: controller, ledger: ledger)
            return
        }
        if controller.ambient.isRunning { controller.ambient.stop() }
        ledger.record(effect, for: controller.device)
        controller.startEffect(effect.flow)
    }

    static func stopFlow(on controller: LightController, ledger: EffectLedger) {
        ledger.forget(controller.device)
        controller.stopEffect()
    }

    /// Plays a live pattern, or stops it if it is the one playing.
    static func toggle(_ pattern: SegmentEffect.Pattern, on ambient: AmbientSync) {
        if isPlaying(pattern, on: ambient) {
            ambient.stop()
        } else {
            // A pattern comes back the way it was last tuned.
            ambient.play(EffectSettingsStore.settings(for: pattern))
        }
    }

    static func isPlaying(_ effect: DeviceEffect, on controller: LightController,
                          ledger: EffectLedger) -> Bool {
        controller.isRunningEffect && ledger.flow(for: controller.device) == effect
    }

    static func isPlaying(_ pattern: SegmentEffect.Pattern, on ambient: AmbientSync) -> Bool {
        ambient.isPlayingEffect && ambient.effect.pattern == pattern
    }

    /// Whether a scene is what the light is showing: its values, and nothing
    /// animating over them. The one predicate both surfaces light a card by.
    static func isShowing(_ preset: Preset, on controller: LightController) -> Bool {
        !controller.isRunningEffect && !controller.ambient.isRunning
            && preset.matches(controller.state, hasBackground: controller.hasBackgroundLight)
    }
}

extension View {
    /// Forgets the recorded flow once the device says nothing is flowing, so a
    /// flow that ended on its own does not light its chip the next time some
    /// other flow runs.
    func forgetsEndedFlows(of controller: LightController, in ledger: EffectLedger) -> some View {
        onChange(of: controller.isRunningEffect) { _, running in
            if !running { ledger.forget(controller.device) }
        }
    }
}
