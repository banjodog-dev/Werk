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
    }

    var exerciseName: String  // fixed for the life of this rest
}
