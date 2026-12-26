import Foundation
import SwiftUI
import AppKit
import Observation

/// Event-driven motion policy with zero timers and zero idle CPU cost (`#39`).
/// Respects macOS Low Power Mode, app active state, specific window occlusion/miniaturization,
/// and SwiftUI `accessibilityReduceMotion`.
@MainActor
@Observable
public final class MotionPolicy {
    public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    public private(set) var isWindowVisible: Bool = true
    public private(set) var isAppActive: Bool = NSApp.isActive

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private weak var targetWindow: NSWindow?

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
            let winObject = note.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let window = winObject else { return }
                if let tracked = self.targetWindow {
                    guard window === tracked else { return }
                } else {
                    guard window.canBecomeMain else { return }
                }
                self.isWindowVisible = window.occlusionState.contains(.visible) && !window.isMiniaturized
            }
        })
        observers.append(nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { [weak self] note in
            let winObject = note.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let window = winObject else { return }
                if let tracked = self.targetWindow, window !== tracked { return }
                self.isWindowVisible = false
            }
        })
        observers.append(nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { [weak self] note in
            let winObject = note.object as? NSWindow
            Task { @MainActor [weak self] in
                guard let self, let window = winObject else { return }
                if let tracked = self.targetWindow, window !== tracked { return }
                self.isWindowVisible = window.occlusionState.contains(.visible)
            }
        })
    }

    /// Scopes occlusion/miniaturization tracking to one specific `NSWindow` (`#39`).
    public func attach(to window: NSWindow?) {
        targetWindow = window
        if let window {
            isWindowVisible = window.occlusionState.contains(.visible) && !window.isMiniaturized
        }
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// True when spatial transitions (zoom, morph, slide) should animate.
    public func allowsSpatialMotion(reduceMotion: Bool) -> Bool {
        !reduceMotion && !isLowPowerMode && isWindowVisible && isAppActive
    }

    /// True when lightweight micro-feedback (lock press, badge pulse) should animate.
    /// Respects Low Power Mode and window visibility (`#39`).
    public func allowsMicroMotion(reduceMotion: Bool) -> Bool {
        !reduceMotion && !isLowPowerMode && isWindowVisible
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
