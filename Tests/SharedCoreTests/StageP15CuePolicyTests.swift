import Foundation
import Testing
@testable import SharedCore

@Suite("v4.0 P1.5: CuePolicy priority, deduplication, cooldowns & mute guard")
struct StageP15CuePolicyTests {

    @Test("Master switch, system mute, hidden window, and background origin drop cues cleanly")
    func guardConditionsDropCues() {
        var policy = CuePolicy()
        let ev = SoundCueEvent(kind: .trash, operationID: "op1", uptime: 10.0)

        let d1 = policy.evaluate(ev, playSounds: false, soundDetail: .all, systemMuted: false)
        #expect(d1 == .drop(reason: "playSounds disabled"))

        let d2 = policy.evaluate(ev, playSounds: true, soundDetail: .all, systemMuted: true)
        #expect(d2 == .drop(reason: "system output muted"))

        let bg = SoundCueEvent(kind: .trash, operationID: "op2", uptime: 10.0, isUserInitiated: false)
        let d3 = policy.evaluate(bg, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d3 == .drop(reason: "background event"))

        let hidden = SoundCueEvent(kind: .trash, operationID: "op3", uptime: 10.0, isAppVisible: false)
        let d4 = policy.evaluate(hidden, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d4 == .drop(reason: "window hidden"))
    }

    @Test("resultsOnly allows Trash/Delete/Undo and filters micro-cues; all allows all 8")
    func soundDetailFiltering() {
        var policy = CuePolicy()
        let collect = SoundCueEvent(kind: .collect, operationID: "c1", uptime: 1.0)
        let d1 = policy.evaluate(collect, playSounds: true, soundDetail: .resultsOnly, systemMuted: false)
        #expect(d1 == .drop(reason: "filtered by resultsOnly"))

        let d2 = policy.evaluate(collect, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d2 == .play(.collect, delaySeconds: 0))

        let trash = SoundCueEvent(kind: .trash, operationID: "t1", uptime: 2.0)
        let d3 = policy.evaluate(trash, playSounds: true, soundDetail: .resultsOnly, systemMuted: false)
        #expect(d3 == .play(.trash, delaySeconds: 0))
    }

    @Test("Duplicate operationID+kind is dropped and collect cooldown (120ms) prevents burst spam")
    func dedupAndCooldown() {
        var policy = CuePolicy()
        let first = SoundCueEvent(kind: .collect, operationID: "item-A", uptime: 5.00)
        let d1 = policy.evaluate(first, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d1 == .play(.collect, delaySeconds: 0))

        // Exact duplicate operation
        let dup = SoundCueEvent(kind: .collect, operationID: "item-A", uptime: 5.50)
        let d2 = policy.evaluate(dup, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d2 == .drop(reason: "duplicate operation cue"))

        // Different item within 120ms cooldown
        let burst = SoundCueEvent(kind: .collect, operationID: "item-B", uptime: 5.06)
        let d3 = policy.evaluate(burst, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d3 == .drop(reason: "cooldown active"))

        // After 120ms cooldown expires
        let later = SoundCueEvent(kind: .collect, operationID: "item-C", uptime: 5.20)
        let d4 = policy.evaluate(later, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d4 == .play(.collect, delaySeconds: 0))
    }

    @Test("Fast permanent delete after commit waits 28ms after Commit finishes")
    func commitToDeleteSpacing() {
        var policy = CuePolicy()
        let commitEv = SoundCueEvent(kind: .commit, operationID: "plan-1", uptime: 20.000)
        let d1 = policy.evaluate(commitEv, playSounds: true, soundDetail: .all, systemMuted: false)
        #expect(d1 == .play(.commit, delaySeconds: 0))

        let deleteEv = SoundCueEvent(kind: .delete, operationID: "plan-1", uptime: 20.050)
        let d2 = policy.evaluate(deleteEv, playSounds: true, soundDetail: .all, systemMuted: false)
        if case .play(.delete, let delay) = d2 {
            // commitEnd (20.112) + 0.028 - 20.050 = 0.090s
            #expect(delay > 0.08 && delay < 0.10)
        } else {
            Issue.record("Expected delayed .delete cue, got \(d2)")
        }
    }
}
