# iPhone Duo

Werk keeps the standard SwiftUI TabView, NavigationStack and toolbars. When built
with the 27.1 SDK, the system places bars vertically on the trailing edge on the
Duo outer display and landscape-native inner display. No 27-only APIs are used.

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
  With the current SDK, confirm the app builds without 27-only APIs.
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

The companion shows up to five recent completed sessions, each session's best set,
the all-time best set, and a minimal estimated-1RM trend. Sets are ranked with the
existing estimator using RIR and snapshotted effective resistance, with loads
converted from each programme's units. Ties prefer the newest session, then the
lowest set index and stable identifier. Warm-ups, incomplete sessions/sets, the
current workout and timed holds do not contribute to strength history. Timed holds
show an explanatory empty state. Exercise-filtered fetches use 60-set pages ordered
by session date; older pages supply the all-time record. History reloads when the
exercise or current session changes.

Run ExerciseCompanionHistoryTests for grouping, estimator ranking, deterministic
ties, exclusions, recent-session limits, chart ordering and empty input. On macOS,
also check the split boundary, focus changes, swaps, independent scrolling and rest
bar navigation after resizing or rotating.
