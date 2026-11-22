import Foundation

/// How the Dynamic Island's ring gauges show remaining rest: whole seconds under a minute ("17"),
/// `m:ss` from a minute up ("1:24"). Compiled into both the app and the widget extension (listed in
/// the WerkWidgets target) so the rule is unit-tested in WerkTests.
///
/// The island ticks with `Text(timerInterval:)`, which always prints `m:ss` ("0:17") and can't be
/// reformatted live. So `style` is picked once, when the activity renders, and the seconds-only look
/// is that same live timer with its "0:" clipped off (two digits, so under ten seconds reads "05").
/// A rest that renders above a minute stays `m:ss` ("0:59"…) until the next activity update.
/// Remaining time rounds UP, so seconds-only never starts while the timer could still read "1:00".
enum RestTimeLabel {
    enum Style: Equatable { case seconds, minutesSeconds }

    /// Whole seconds left, rounded up and never negative.
    static func wholeSeconds(remaining: TimeInterval) -> Int {
        guard remaining.isFinite, remaining > 0 else { return 0 }
        return Int(remaining.rounded(.up))
    }

    static func style(remaining: TimeInterval) -> Style {
        wholeSeconds(remaining: remaining) < 60 ? .seconds : .minutesSeconds
    }
}
