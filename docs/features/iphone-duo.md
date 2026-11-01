# iPhone Duo

Werk keeps the standard SwiftUI TabView, NavigationStack and toolbars. When built
with the 27.1 SDK, the system places bars vertically on the trailing edge on the
Duo outer display and landscape-native inner display. The iOS 27 navigation-bar
minimization override is availability-guarded; the deployment target remains 26.0.

Layout follows available container width only. Dashboards use two masonry columns
at 760pt, capped at 1100pt; below that they use one column capped at 680pt.
Horizontal dashboard padding is 20pt below 600pt and 28pt otherwise. Headline
sections span both columns. On Progress the segmented picker and the insight selector
span both columns; the cards below flow into the two columns. Settings cards flow independently.

Today preserves workout order in one centred 680pt column below 760pt, including
its bottom safe-area controls. Scroll-based sheets, coach messages/input and onboarding also
use the readable width. Form/List screens retain system sizing.

Portrait and both landscape directions are enabled, allowing tent mode on the
outer display. The inner display ignores the supported-orientations key.

## Verification

- Run AdaptiveLayoutTests for thresholds, spacing, shortest-column placement and
  full-width barriers.
- Compare existing portrait iPhones with the previous layout (20pt gutters).
- Check outer display around 466×678, inner at 951×669 and turned at 669×951;
  also resize across 759.9/760pt. Check rotation and tent mode.
- With a 27.1 SDK build, confirm native vertical bars consume space correctly.
  Build with Xcode 27.2 and check the iOS 26 fallback as well.
- Check long/expanded dashboard cards, empty states, chat keyboard, large text,
  sheets, and Today rest/paused/continuation controls and scrolling. Confirm
  controls remain inside safe areas in every posture.

Xcode builds and simulator/device checks must be performed on macOS.

## In-workout split

At an available container width of 760pt or more, Today places the existing workout
scroll on the left and an independently scrolling exercise companion on the right,
capped together at 1100pt. The companion follows the same next-set/focus decision
as the workout cue, including out-of-order lifts and session swaps. After the final
set it retains the focused lift. Narrow widths retain the original workout content
and controls. The existing rest, pause and continuation controls stay on the left;
there is only one timer.

The split uses an inline title, always-visible navigation/tab bar backgrounds and
hidden scroll-edge effects. Tab minimization is disabled at wide widths, and
navigation-bar minimization is disabled in the split on iOS 27. The panes use a
plain HStack with per-pane scroll-edge effects hidden for the fixed bars.
Narrow layouts retain automatic bar behavior.

The companion shows up to five recent completed sessions, each session's best set,
the all-time best set, and a minimal estimated-1RM trend. Sets are ranked with the
existing estimator using RIR and snapshotted effective resistance, with loads
converted from each programme's units. Ties prefer the newest session, then the
lowest set index and stable identifier. Warm-ups, incomplete sessions/sets, the
current workout and timed holds do not contribute to strength history. Timed holds
show an explanatory empty state. Exercise-filtered fetches use 60-set pages ordered
by session date; older pages supply the all-time record. History reloads when the
exercise or current session changes.
Same-exercise refreshes retain the displayed history until replacement results
arrive (also on failure); changing exercise clears the previous lift's history.

Run ExerciseCompanionHistoryTests for grouping, estimator ranking, deterministic
ties, exclusions, recent-session limits, chart ordering, reload retention and empty input. On macOS,
also check the split boundary, focus changes, swaps, independent scrolling and rest
bar navigation after resizing or rotating.
On the Duo with Xcode 27.2, use actual finger drags, flicks and edge overscroll in
both panes with the vertical bars visible. The idle pane's content position must
remain fixed. Repeat with the keyboard, active rest timer, paused/continuation
bars, session reloads and rotation across 760pt; check controls clear all bars.

## Outer-display rest controls

On iOS 27.1+, Today uses compact horizontal size class together with a non-nil
`toolbarVerticalEdge` to select the outer rail layout; it does not match screen
sizes or query a main screen. Regular-width inner layouts retain their controls.
The rest countdown is a native `.bottomBar` toolbar item with
`.axisBehavior(.verticalPreferred)` and high visibility priority. The system
places it below the top navigation actions and before the tabs in the shared
vertical rail, handles either rail edge, and manages overflow when space is tight.
There is no content overlay or guessed rail coordinate for the compact timer.

The rail item hides its system shared background and draws a 44pt interactive
glass circle matching the system rail glass. A 3pt smoothly depleting progress
ring traces its outer edge clockwise from 12 o’clock around the countdown.
Tap it to unfold the rest card. The ring stays visible, showing only a minimise
symbol inside while open;
tap it again to fold the card back into the item. Reduce Motion or an unmeasured
rail item uses a fade. Every new rest ID resets expansion, including when a new
rest replaces an active rest; adjustments and pause/resume retain the same ID.
Ending or skipping rest removes both presentations. Pause and continuation cues
keep their existing behavior. In book pose the earlier inline companion controls
remain above the companion panel.

On macOS, run AdaptiveLayoutTests and check outer portrait/tent layouts with the
native rail: initial compact timer, expansion, collapse, ±15s, Skip, expiry,
replacement rests, tap-to-scroll, pause/resume, tab switching, large text and
keyboard overflow. Rotate/unfold through inner portrait, chair and book, and
check iPad and ordinary iPhone layouts. Native rail spacing and overflow still
require simulator/device verification.
