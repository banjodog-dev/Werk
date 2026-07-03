import Foundation
import ActivityKit

/// Describes the rest-timer Live Activity. Compiled into BOTH the app and the widget extension
/// (listed explicitly in the WerkWidgets target) so the two processes agree on the shape — this is
/// Apple's recommended "shared attributes file" pattern; no shared framework needed.
struct RestActivityAttributes: ActivityAttributes {
    /// Live, mutable state the lock screen / Dynamic Island renders.
    struct ContentState: Codable, Hashable {
        var endDate: Date     // when rest ends — the views count down to this with Text(timerInterval:)
        var total: Int        // full rest length in seconds, for the progress bar
        // Preformatted "what's next" line (e.g. "82.5 kg × 8"), or nil when there's no next set to
        // preview. The app owns the formatting (units, ×, rep count); the widget just renders the
        // string with a localized "Next:" prefix. Optional so the "Next:" line is simply hidden
        // when absent, and so older-shaped states (no nextSet) decode cleanly.
        var nextSet: String? = nil
    }

    var exerciseName: String  // fixed for the life of this rest
}
