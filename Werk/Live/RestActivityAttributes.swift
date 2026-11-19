import Foundation
import ActivityKit

/// Describes the workout Live Activity. Compiled into BOTH the app and the widget extension (listed
/// explicitly in the WerkWidgets target) so the two processes agree on the shape — Apple's
/// recommended "shared attributes file" pattern; no shared framework needed.
///
/// Scope: ONE activity spans a whole workout. It is created when the workout starts and ended when it
/// completes / cancels / skips. Between sets it renders a "working" card (current exercise + set
/// position + the elapsed clock); during a rest it overlays a live countdown with +30s / Skip
/// controls (the in-app bar keeps ±15s), then a brief green "Go" when it ends on time. `pausedAt` freezes both clocks; otherwise `restEnd` selects working or resting. The same activity
/// surfaces on the iPhone lock screen, the Dynamic Island, AND — with no watch app — the Apple Watch
/// Smart Stack (see `RestLiveActivity`'s `.supplementalActivityFamilies`).
struct RestActivityAttributes: ActivityAttributes {
    /// Live, mutable state the lock screen / Dynamic Island / Apple Watch Smart Stack renders.
    struct ContentState: Codable, Hashable, Sendable {
        // MARK: Working-phase content (shown between sets, when `restEnd` is nil)
        var exercise: String = ""      // the next-up working set's exercise — what to do now
        var setLabel: String? = nil    // e.g. "Set 2 of 4"; nil when nothing is left to do
        var elapsedStart: Date? = nil  // original start shifted by completed workout pauses
        var pausedAt: Date? = nil      // freezes both workout and rest clocks

        // MARK: Rest overlay — `restEnd` is retained while paused so the remaining time survives relaunch
        var restEnd: Date? = nil       // the views count down to this with Text(timerInterval:)
        var restTotal: Int = 0         // full rest length in seconds, for the progress bar
        var restExercise: String? = nil // the exercise being rested FROM (rest-card header), which can
                                        // differ from `exercise` on the set that crosses into a new movement
        // Preformatted "what's next" line (e.g. "82.5 kg × 8"), or nil when there's nothing to preview.
        // The app owns the formatting (units, ×, rep count); the widget renders it with a "Next:" prefix.
        var nextSet: String? = nil
        var restID: String? = nil
        var restOrder: Int? = nil
        var restSetIndex: Int? = nil
        /// Set while the brief "Go" presentation shows after a rest ends on time. Optional so state
        /// saved before this field existed still decodes. `restID` and `nextSet` are retained during
        /// Go so the delayed dismissal can verify it is still the same Go, and the card can preview
        /// what's next.
        var goUntil: Date? = nil

        /// True while a rest countdown is live. A paused workout shows its frozen workout clock.
        var isResting: Bool { restEnd != nil && pausedAt == nil && goUntil == nil }
        /// True during the short "Go" presentation (never while paused).
        var isGo: Bool { goUntil != nil && pausedAt == nil }
        /// How long "Go" stays up before the working card returns.
        static let goDuration: TimeInterval = 3
        var isPaused: Bool { pausedAt != nil }

        func elapsedSeconds(startedAt: Date, now: Date = Date()) -> Int {
            max(0, Int((pausedAt ?? now).timeIntervalSince(elapsedStart ?? startedAt)))
        }

        /// Install the rest overlay and the card that must be revealed when it ends in one state
        /// transition. This cannot rely on a later SwiftUI `onChange`: while the phone is locked,
        /// that update may not run before the countdown clears and would reveal the previous lift.
        mutating func beginRest(end: Date, total: Int, restExercise: String,
                                nextSet: String?, workingExercise: String,
                                workingSetLabel: String?) {
            exercise = workingExercise
            setLabel = workingSetLabel
            restEnd = end
            restTotal = max(1, total)
            self.restExercise = restExercise
            self.nextSet = nextSet
            goUntil = nil  // a reused state must never keep a stale Go flag
        }

        /// Replace the countdown with the "Go" presentation. Keeps `restID` / `nextSet` (see `goUntil`).
        mutating func enterGo(until: Date) {
            restEnd = nil
            restTotal = 0
            restOrder = nil
            restSetIndex = nil
            goUntil = until
        }

        /// Leave "Go" and return to the plain working card.
        mutating func clearGo() {
            clearRest()
        }

        /// Remove only the countdown overlay. The next working exercise/set installed at rest start
        /// deliberately survives and is what the lock screen, Dynamic Island and Watch reveal.
        mutating func clearRest() {
            restEnd = nil
            restTotal = 0
            restExercise = nil
            nextSet = nil
            restID = nil
            restOrder = nil
            restSetIndex = nil
            goUntil = nil
        }
    }

    var startedAt: Date   // original workout start; mutable elapsedStart accounts for pauses
    var dayName: String   // e.g. "Push A" — the card header
    var workoutID: String? = nil

    /// Hard upper bound on a workout's life. `staleDate` and the launch/foreground orphan sweep
    /// (`RestActivityController.endIfExpired`) key on it, so a force-quit mid-workout can't leave a
    /// card lingering forever — ActivityKit has no background auto-dismiss without push, which we
    /// don't use. Comfortably longer than any real session.
    static let maxDuration: TimeInterval = 6 * 3600
}
