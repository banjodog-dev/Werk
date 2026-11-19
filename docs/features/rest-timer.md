# Rest timer and workout flow

The next-set cue follows the last exercise and set the lifter actually recorded. It continues forward within that exercise, returns to earlier unfinished sets in the same exercise, then moves to later exercises and wraps to earlier unfinished exercises. Logging a different lift changes the focus immediately. Warm-ups update focus without starting an automatic rest; starting a timed hold ends the preceding rest.

The in-app bar distinguishes **Rest after [exercise]** from **Next: [exercise and target]**. One resolver supplies the working card, next-set preview and notification exercise. It uses the performed log's exercise, current entered load/reps, actual equipment increment, load convention and display units. Timed holds display seconds. Reduced drops and rest-pause bursts have their own labels rather than inflated numbered-set totals. Travel sets still count as numbered sets.

## Behaviour reviewed

- Jumping ahead, returning to earlier lifts and alternating exercises: follow the latest recorded set rather than restarting at the first incomplete programme row.
- Out-of-order sets: continue forward from the set just recorded, including a drop/continuation, before returning to earlier unfinished work.
- Drop and myo continuations: no rest; rest-pause continuations: 15 seconds; normal sets and transitions between exercises: the performed exercise slot's usual rest.
- Edits, swaps, changed set counts and omitted exercises: refresh the next-set content without restarting the countdown. Stopped Rebuild exercises are excluded from the next-up choice.
- Undo: only undoing the set responsible for the current rest stops that rest. Correcting an unrelated earlier set does not interrupt it. Removing/replacing that source or stopping it for Rebuild pain also clears it.
- All available work finished: no invented next exercise; the notification and working card direct the user to review/finish the workout.
- Tabs, foreground/background and relaunch: one shared timer observes a device-local saved countdown. Live Activities can be disabled without losing the in-app rest. Relaunch resumes the workout owning an unexpired rest, including an out-of-order day or travel session.
- Starting a new rest replaces the previous one. Zero-duration requests clear the old rest. Switching workout, cancelling, skipping, finishing, archiving or restoring a backup clears obsolete rest state/notifications.
- App, lock-screen, Dynamic Island and Watch controls share the saved countdown and one serial ActivityKit writer. Every rest has its own identifier, so a delayed action from an older card cannot adjust/skip its replacement.
- Both adjustment surfaces clamp to at least one second and refuse to resurrect an expired rest. Expiry alerts once; late foreground/relaunch and Skip stay silent. The progress fraction is clamped to 0…1 and counts down consistently.
- Recovery reminders and rest notifications use separate identifiers; changing either feature does not cancel the other's notifications.
- The in-app rest bar offers ±15s / Skip. The Dynamic Island (compact: draining ring + `m:ss` countdown; expanded and lock screen: exercise, next set, big countdown, progress bar), lock screen and Watch Smart Stack offer +30s / Skip.
- When a rest ends on time the Live Activity shows a green "Go" for about three seconds, then returns to the working card. The activity itself is never ended. Skip and late/expired restores clear the rest silently without Go. The delayed dismissal only acts if the activity still shows that same Go (rest ID guard), so it cannot clear a newer rest.
- Tapping a rest notification or the Live Activity's workout link opens Today, including when another tab was selected. The `werk://rest` and `werk://today` routes are explicitly registered.

Exercise/set focus uses additive optional model fields and optional backup fields. Existing backups default to programme order until the next set is recorded. The short-lived countdown stays on the device rather than syncing to another person's timer or being restored from a workout backup. Existing rest audio/notification delivery behaviour is retained; physical-device audio and Watch presentation still require device checks.

## Verification

`WorkoutFlowTests` exhaustively covers every completion mask across a six-set, three-exercise workout and every exercise focus, plus explicit forward/wrap, alternating, continuation, stopped, undo, swap, unit, hold and backup cases. `RestCountdownTests` covers restoration without a Live Activity, target edits without deadline changes, replacement, stale widget actions, ± adjustments, expired clocks, workout switching, single expiry alerts and silent skips/late wakes. Audio output is injected in timer tests so the simulator's host audio service is not required for deterministic timing assertions.

20 September 2026: all 211 tests passed (`build/rest-flow-verified-tests.log`), followed by a successful final app/widget build with notification-to-Today routing (`build/rest-flow-final-build.log`); the built app's URL registration was checked. The final timer simulator interaction was blocked by the Mac being locked. Earlier in this change, the recovery reminder was visually verified through permission, notification display, cold-launch routing and submitting the matching recovery form. No TestFlight release has been made.
