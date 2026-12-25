import Foundation
import SwiftUI
import AppKit
import Observation

/// Event-driven motion policy with zero timers and zero idle CPU cost.
/// Respects macOS Low Power Mode, window occlusion/miniaturization, and SwiftUI `accessibilityReduceMotion`.
@MainActor
@Observable
public final class MotionPolicy {
    public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    public private(set) var isWindowVisible: Bool = true
    public private(set) var isAppActive: Bool = true

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    public init() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        })
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isAppActive = true }
        })
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isAppActive = false }
        })
        observers.append(nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow, window.canBecomeMain else { return }
            let visible = window.occlusionState.contains(.visible) && !window.isMiniaturized
            Task { @MainActor [weak self] in self?.isWindowVisible = visible }
        })
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// True when spatial transitions (zoom, morph, slide) should animate.
    public func allowsSpatialMotion(reduceMotion: Bool) -> Bool {
        !reduceMotion && !isLowPowerMode && isWindowVisible
    }

    /// True when lightweight micro-feedback (lock press, badge pulse) should animate.
    public func allowsMicroMotion(reduceMotion: Bool) -> Bool {
        !reduceMotion && isWindowVisible
    }

    /// Recommended spring animation, or `nil` when motion should collapse immediately to the target state.
    public func spring(duration: Double, bounce: Double, reduceMotion: Bool) -> Animation? {
        guard allowsSpatialMotion(reduceMotion: reduceMotion) else { return nil }
        return .spring(duration: duration, bounce: bounce)
    }

    /// Recommended ease animation, or `nil` when motion is disabled.
    public func easeOut(duration: Double, reduceMotion: Bool) -> Animation? {
        guard allowsMicroMotion(reduceMotion: reduceMotion) else { return nil }
        return .easeOut(duration: duration)
    }

    /// UI progress throttle interval: 10 Hz normal, 4 Hz in Low Power Mode.
    public var progressMinInterval: TimeInterval {
        isLowPowerMode ? 0.25 : 0.10
    }
}
