import Foundation
import AppKit

/// Repeats an action often while somebody is looking at the result and rarely otherwise.
@MainActor
final class AdaptivePoller {
    private let liveInterval: TimeInterval
    private let idleInterval: TimeInterval
    private let action: @MainActor () -> Void
    private var timer: Timer?
    private var viewers = 0
    private var observer: NSObjectProtocol?

    init(live: TimeInterval, idle: TimeInterval, action: @escaping @MainActor () -> Void) {
        liveInterval = live
        idleInterval = idle
        self.action = action
    }

    func start() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.visibilityChanged() }
        }
        reschedule()
    }

    func addViewer() {
        viewers += 1
        if viewers == 1 { visibilityChanged() }
    }

    func removeViewer() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { reschedule() }
    }

    private var isWatched: Bool { viewers > 0 && NSApp?.occlusionState.contains(.visible) == true }

    private func visibilityChanged() {
        if isWatched { action() }
        reschedule()
    }

    private func reschedule() {
        let interval = isWatched ? liveInterval : idleInterval
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.action() }
        }
        next.tolerance = interval * 0.2
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
}
