# TestFlight — external testing setup

Internal testing needs nothing extra. **External** testing requires the items below, entered in
App Store Connect → your app → **TestFlight**. Apple runs a one-time **Beta App Review** on the
first external build (usually < 24h).

## 1. Privacy Policy URL (required)

```
https://werk-proxy.vercel.app/privacy.html
```

Source lives at `proxy/public/privacy.html` and is served by the existing Vercel project. To update
it: edit that file and run `cd proxy && vercel deploy --prod --scope jvadnais-1029s-projects`.

## 2. Test Information (TestFlight → Test Information)

- **Feedback email:** `jvadnais@mac.com`  *(change if you want a different inbox)*
- **Privacy Policy URL:** the URL above
- **Marketing URL:** *(optional — leave blank)*

**Beta App Description** (shown to testers):

> Werk builds personalised strength-training programmes around your goal, experience, equipment and
> schedule. Log sets, follow load and rep progression, review workout history, and adapt sessions for
> travel or a limited gym. Rebuild is an eight-week alternative with manageable volume, generous reps
> in reserve, and readiness, pain and recovery check-ins. This beta includes four themes, including
> Prism, plus exercise guidance, rest timers and optional Apple Health and iCloud support.

## 3. Contact info (Beta App Review)

Required on the first external submission — fill these in ASC:

- First / last name: **[your name]**
- Email: `jvadnais@mac.com`
- Phone: **[your phone]**  *(required by Apple; not stored in the repo)*

## 4. "What to Test" (per-build notes — optional but recommended)

**Build 58 (1.2.2) — book pose and hiding the coach chat:**

> - On iPhone Duo, start a workout with the inner display in landscape and half-fold it into book pose. The workout and history panes should move off the fold with a gap between them. Open it flat again and the split should go back to even halves.
> - In Settings, turn off **Show coach chat**. The coach chat button should disappear from the workout screen. Turn it back on and the button returns.

**Build 57 (1.2.2) — iPhone Duo workout split:**

> - On the iPhone Duo inner display in landscape, start a workout. The workout should be on the left, with a history panel for the current exercise on the right.
> - Check the history panel: best set overall, your last 5 sessions for that lift, and the estimated 1RM trend chart. Tap a different exercise and the panel should follow it.
> - Scroll each side on its own. The other side should stay completely still, including near the top and bottom and while the rest timer is running.

**Build 56 (1.2.2) — iPhone Duo support:**

> - On iPhone Duo, use Werk on both the outer and inner displays. It should fill the screen, with the tab bar and toolbars drawn vertically on the right edge.
> - Rotate to landscape on any iPhone. Werk now allows landscape; check nothing is clipped or overlapping.
> - On wide screens (the Duo inner display or landscape), Programme, Progress, Settings and Rebuild should show two columns. Other screens should keep a readable centred column.

**Build 54 (1.2.2) — pause and resume workouts:**

> - Pause an active workout from the header or workout menu, then resume when ready. The workout clock, rest countdown and timed holds should stop during the break.
> - Close and reopen Werk while paused. Your workout and remaining rest should stay paused, with set editing disabled until you resume.
> - Check the Lock Screen and Live Activity while paused and after resuming. Rest alerts should stay silent during a pause and return for the remaining rest after resuming.
> - Finish a workout after one or more breaks, including while paused. Workout duration and Apple Health should exclude paused time. Check history, backup restore and iCloud sync.

**Build 53 (1.2.2) — Essentials and a fresh starting point:**

> - Choose Essentials as its own goal when starting a programme. Try three full-body workouts around an hour each, or four shorter sessions. Check the foundational lifts, accessory variety and steady RIR 2 targets.
> - On the three-day plan, use Add bonus workout for an optional fourth session. It should preserve your next A/B/C workout and your regular progression. Check exercise swaps, entered loads and resuming after relaunch.
> - During new programme setup, enable Reset baseline & PRs and review your personalised starting weights. Use the minus and plus buttons to adjust all suggestions in 5% steps. Cancelling should leave your current programme and records unchanged; confirming should start the new programme with the reviewed weights.
> - Reset baseline & PRs is also available in Settings. Historical workout weights and reps should remain intact, while new progression and PR comparisons start from the reset. Check kilograms/pounds, assisted lifts, backups and iCloud sync.
> - Check small-screen layout, larger text and the standalone Essentials goal selection. Please report unexpected targets or missing history with the exercise and steps to reproduce.

**Build 52 (1.2.2) — chat stays clear of the rest timer:**

> - During a workout, start a rest and confirm the coach chat button sits above the entire timer without covering its text or controls. Check small screens and larger text sizes, including when the next-set line wraps.
> - Open and close chat during a rest, adjust the timer, and tap Skip. The chat button should remain available and return to its normal position when the rest ends. Also check no-rest continuation cues.
> - Week 1 of a standard new programme should start at RIR 3. A regression check covers every workout after previous programme history. The reported one-off RIR 2 display was not reproduced; if it recurs, capture the workout/week and set before editing it.

**Build 51 (1.2.2) — clearer Rebuild recovery and rest timers that follow your workout:**

> - Rebuild keeps workout history without PR or load-milestone celebrations. Readiness asks about pain anywhere, with no assumed elbow or palm injury.
> - Before saving check-ins, review the effect on training and each lift's next target. Check in before strength training, when finishing, and once from the following day. Comfortable recovery alone does not guarantee a load increase; the first possible increase follows a successful Week 3 workout.
> - Allow notifications for one recovery reminder at 9am the next day. Tap it to open the matching workout's check-in, including with the app closed. Saving the check-in should clear its reminder. Reminders can be disabled in Settings and do not repeat for old unanswered checks.
> - Log your own cardio activity, minutes, date and notes. Search the exercise library to swap lifts for today or future weeks; readiness changes should preserve your choices and entered loads.
> - Jump ahead or alternate exercises, then tick a set. The rest timer, notification and lock-screen/Watch card should follow the lift and set you actually logged. Check the separate “Rest after” and “Next” lines, plus edited loads/reps, substitutions, timed holds, drops and rest-pause sets.
> - Try undo, +/-15 seconds, Skip, tab changes and relaunch during a rest. A delayed control from an older rest should not affect a new one. Expiry should alert once; returning after expiry or skipping should stay silent. Tapping the rest notification or Live Activity should open Today.
> - Check existing workout history and iCloud sync. Please report physical-device audio, Watch display or Prism scrolling issues with the steps to reproduce them.

**Build 50 (1.2.2) — Rebuild programme and smoother Prism rendering:**

> - Start an eight-week Rebuild plan from Settings → Start a new programme → Rebuild. It should appear in the programme choices and preserve previous programmes and workout history. Preview a new design should let you inspect it without activating it.
> - Week 1 uses two working sets for main lifts and one for accessories, at RIR 4–5: Strength A totals 10 sets. Week 2 uses two sets each at RIR 4; Weeks 3–4 use RIR 3; Weeks 5–7 mostly RIR 2–3. Week 8 holds at two sets for reassessment. No automatic third sets or intensity techniques.
> - Try readiness, set pain/RIR, post-workout and next-day check-ins. Recovery concerns should reduce the work or prevent starting; missing feedback must hold progression. Check that substitutions and completed work remain accurate in History and backups.
> - An existing unstarted Rebuild workout should pick up the revised targets without losing its weights or notes. Started or recorded workouts should stay intact.
> - Scroll across Today, Programme, Progress and Settings in Prism. Shared cards now use lighter rendering; please check smoothness on your iPhone and report any remaining jitter. Check readability and Reduce Transparency too.

**Build 49 (1.2.2) — selectable themes and workout polish:**

> - Choose Classic, Slate, Spice or the new frosted-glass Prism theme in Settings → Themes. Your selection should persist after relaunch.
> - Check that switching themes keeps your running workout, entered sets and timer intact.
> - Try the refined workout list, exercise demo/notes/swap menus, and drop-set/rest-pause flows.
> - Try the subtle button and set-completion feedback, plus rolling rest-timer digits when adding or subtracting 15 seconds. Check Reduce Motion and Reduce Transparency.
> - Check accurate load display, swapped exercise demos, and backup export/restore including notes and setup reminders.
> - Flag readability, touch-target or contrast issues, particularly with larger text and on a physical iPhone.

**Build 48 (1.2.2) — safer new programmes and intentional exercise variety:**

> This build fixes programme regeneration carrying old personal-best progression into a supposedly
> fresh Week 1, and makes exercise reuse an explicit choice.
>
> - **Safe Week 1 loads:** create a new programme after training an exercise in an older programme.
>   The new target should be recalculated for its new rep range and Week 1 RIR, never exceed the
>   latest demonstrated load, and never add an automatic progression step.
> - **Manual corrections stay yours:** lower a recommended load and complete the workout. That load
>   should remain the demonstrated starting point rather than being overwritten by an estimate.
> - **Exercise rotation:** choose Keep familiar, Refresh accessories, or Maximum variety during
>   programme setup. Compounds may remain familiar under the default option, while accessories
>   should rotate where suitable alternatives exist.
> - **Programme history is preserved:** starting again archives the previous programme instead of
>   deleting it, keeping its completed sessions and load metadata available for safe recommendations.
> - **Profile changes take effect:** changing goal, days per week, units, or rotation should update
>   the active training profile rather than leaving an older duplicate in control.

**Build 47 (1.2.2) — calmer block restarts and travel-week control:**

> This build fixes Block 2 opening too aggressively and lets a travel workout remain maintenance
> instead of silently consuming a programmed workout.
>
> - **Week 7 restart:** the first week of a new block should return to demonstrated early-block work
>   (roughly the prior block's Week 2), capped by what you showed at the new high-RIR target. It must
>   not apply a blanket percentage bump or manufacture a load PR.
> - **Existing Week 7 repair:** an open, untouched Week 7 that was staged by the old rule should
>   correct itself on launch. A workout where you already logged a set, and later manual edits, must
>   remain untouched.
> - **RIR gate:** hitting the reps far below the prescribed RIR should hold the target instead of
>   progressing; being within one RIR remains acceptable.
> - **PR wording:** a genuine strength improvement shows **PR**. Merely using the hardest external
>   load so far shows the separate **LOAD** milestone and must not be presented as a strength PR.
> - **Travel completion choice:** finish a travel session and choose either **Count as Week N
>   workout** or **Log as maintenance — keep Week N open**. Both choices should save History, Health
>   and streak credit; maintenance must leave the programmed workout available and must not advance
>   its load, reps or training week.

**Build 46 (1.2.2) — EZ-bar weight is one total, not per hand:**

> EZ-bar and other primary barbell movements now show one total bar weight instead of being
> mistaken for a pair of dumbbells merely because the exercise also supports a dumbbell variant.
>
> - **Single total weight:** open an EZ-bar curl or skullcrusher. It must not show the blue
>   “Dumbbells · weight per hand” label; the entered load is the total weight of the bar and plates.
> - **Existing programmes migrate cleanly:** an older 15 kg-per-hand representation should become
>   one 30 kg total without changing effective load, estimated strength or training volume.
> - **Custom EZ-bar exercises:** add an exercise with “EZ bar” or “EZ-bar” in its name and confirm it
>   is treated as one bar, including when the offline fallback classifier is used.
> - **Dumbbells stay per hand:** ordinary two-dumbbell movements such as dumbbell curls and presses
>   should still show and calculate weight per hand.

**Build 45 (1.2.2) — travel loads grounded in your real strength:**

> Build 45 supersedes build 44. Travel sessions no longer let a generic cold-start estimate drag a
> familiar lift far below the load you have already demonstrated, and brand-new hotel substitutes
> now inherit an adjusted strength anchor from the matching programmed slot.
>
> - **Familiar travel lifts:** generate a travel session that keeps exercises you have logged before.
>   They should start from the latest real working load rather than a tiny population estimate (for
>   example, a 57.5 kg pec deck must not become 10 kg, or a 10 kg lateral raise become 4 kg).
> - **New substitutes:** generate a mirror session where the available equipment forces a different
>   exercise. Its load should be derived from the corresponding programmed movement with reps, RIR,
>   movement strength and implement count accounted for. In particular, two-dumbbell exercises must
>   show the sensible per-hand load rather than dividing an already-low estimate again.
> - **Programme remains protected:** complete the travel workout and confirm it earns history/streak
>   credit without changing the normal Push/Pull/Legs prescription when you return.

**Build 44 (1.2.2) — trustworthy deloads and an explicit Monday rollover:**

> This build fixes a deload that could look like a normal progression when workouts were completed
> out of order, and makes unfinished training weeks predictable when a new calendar week begins.
>
> - **Deload prescription:** open a deload workout after training the preceding week out of order.
>   Every exercise should use recovery work: roughly 90% of the latest accumulation load, the bottom
>   of its rep range, about half the normal sets, and the high deload RIR. Drop sets, AMRAP finishers,
>   rest-pause work and warm-ups should not appear in the concrete deload rows.
> - **No stale progression:** opening or completing an older/backfilled workout must not overwrite a
>   newer prescription or turn a later deload back into normal loading.
> - **Monday rollover:** leave one or more workouts unfinished, then open Werk after the next Monday.
>   Werk should say the training week is still open and offer two explicit choices: continue that
>   week, or skip its remaining workouts and start the next training week. Nothing is auto-skipped.
> - **Continue means continue:** choose Continue and confirm the missed workouts remain available.
>   Werk should not ask again during the same calendar week; if they are still open next Monday, it
>   may ask again.
> - **Finish a carried deload:** choose Finish deload. The remaining recovery workouts should be
>   marked skipped without earning load/reps progression, and the next workout should start the new
>   block at its proper Week 7 targets.
**Build 43 (1.2.1) — stable PRs, correctly sequenced rest alerts, and honest coach changes:**

> Build 43 supersedes build 42. It keeps the coach fixes and closes a second PR edge case found in
> weighted pull-ups, plus a lock-screen / Watch Live Activity sequencing issue.
>
> - **Weighted pull-up PR sanity:** after `+6 kg × 8`, a later `+5 kg × 8` must not show a PR even if
>   Apple Health has changed your bodyweight between sessions. Werk now compares bodyweight movements
>   at one normalised bodyweight, so only the visible load/reps performance can move the record.
> - **Existing false badges repair themselves:** opening this build runs a one-time chronological
>   recheck of saved PR badges, including the weighted pull-up case above.
> - **Rest → next exercise:** finish the last set of one exercise and lock the phone during the rest.
>   When rest reaches zero (or you tap Skip), the lock screen, Dynamic Island and Watch card should
>   reveal the next exercise and `Set 1 of N`, never the exercise you just finished.
> - **Rest notification wording:** the completion notification now names the exercise that is actually
>   next. If Siri speaks it through AirPods, CarPlay or Apple Watch, that is Apple's per-device
>   **Announce Notifications** feature—not an AI coach voice. Settings → Rest alerts explains this and
>   links to the system notification controls.
> - **Coach equipment limits:** in a normal session or deload, ask the coach to work around a lower
>   dumbbell/machine maximum. It should propose concrete today-only load/reps/set changes for every
>   affected exercise, require **Apply**, preserve the normal programme, and explicitly explain any
>   request it cannot perform instead of replying "Okay".
> - **RIR PR sanity:** `40 kg × 8 @ RIR 4` after `42.5 kg × 10 @ RIR 0` must not show a PR.

**Build 42 (1.2.1) — honest coach adjustments and trustworthy PR badges:**

> This build fixes two cases where Werk claimed something had happened when it had not: the coach
> could reply "Okay" without changing the workout, and an easier set could receive a PR badge from
> unused-rep estimates rather than completed performance.
>
> - **Equipment limits in a normal workout:** during any programmed session — including a deload —
>   tell the coach that a dumbbell or machine has a lower maximum. It should propose concrete changes
>   to today's load, reps and/or sets for every affected exercise. Changes still require **Apply**.
> - **No false acknowledgement:** if the coach cannot safely turn a request into a workout change, it
>   should explain the limitation instead of replying "Okay" and doing nothing.
> - **Temporary means temporary:** applied equipment changes are labelled as temporary. Finish the
>   workout and confirm the normal programme target is preserved for next time; the workout summary
>   should not criticise the deliberately reduced load or carry it forward.
> - **PR sanity:** a 40 kg × 8 overhead press at RIR 4 after 42.5 kg × 10 at RIR 0 must not show a PR.
>   PR badges now compare completed load and reps; RIR-adjusted estimates remain available to coaching
>   but no longer manufacture records from reps that were never performed.

**Build 41 (1.2) — Strength Balance, clearer Progress navigation, and PR milestones that stay earned:**

> This build adds a long-horizon Strength view beside the existing recovery map and fixes PR badges
> when several sets improve during one exercise.
>
> - **Strength Balance:** open Progress → Lifts → Strength. Confirm the body map uses blue/violet
>   strength colours rather than recovery colours, and that scores use the most recent 12 weeks.
>   A score of 100 represents the selected experience standard.
> - **Clearer navigation:** Lifts/Workouts remains the main segmented control. Recovery and Strength
>   should appear as two distinct icon cards ("7-day fatigue" and "12-week balance"), making this
>   choice visually different from the main view switch.
> - **Balance comparisons:** check horizontal push/pull, vertical push/pull, and knee/hip balance.
>   Each result should cite its supporting lifts; a missing side should ask for more data.
>   Recommendations should require repeat recent evidence and a meaningful gap of at least 15%.
> - **No misleading comparisons:** timed holds, carries, isolation movements, and unresolved custom
>   exercises should not create a balance score. The view should explain exclusions or low confidence.
> - **PR milestones:** when set 1 beats history, an identical set 2 repeats it, and set 3 improves
>   again, sets 1 and 3 should show PR badges while set 2 does not. One useful check is Romanian
>   Deadlift at 92.5 kg × 8, 8, 10 after a 90 kg history, or an equivalent pattern.
> - **Regression:** Recovery should still show seven-day decaying muscle fatigue; lift history charts,
>   recommendations, and normal progression should otherwise be unchanged.

**Build 40 (1.1.1) — the Programme tab becomes a live training dashboard, without the history-loading freezes:**

> This build makes the Programme tab useful once you are several weeks into a plan. It now explains
> where you are in the block, what has changed for your next exposures, and how recent training is
> affecting the projected finish. It also moves the expensive history work off the interface thread.
>
> - **Cold launch stays responsive:** open Werk with several weeks of workout history. While the
>   Today tab is loading its “on deck” summary, the tab bar and workout controls should remain
>   responsive—there should be no 10–20 second freeze.
> - **Programme opens promptly:** switch to Programme and try scrolling or switching straight back.
>   The dashboard may briefly say it is updating, but the app itself should never lock up.
> - **“What changed for next time”:** after completing a workout, check this section. It should clearly
>   show whether each recent lift earned more load/reps, held steady, backed off, or entered a
>   deload/new block. The date is the workout that caused the change; a skipped workout should not
>   create an adaptation.
> - **Week and day status:** the block map and “This week” card should agree with Today. Skipping a
>   workout advances the programme-wide week/day sequence but does not falsely progress that day’s
>   loads or reps.
> - **Evolving targets:** expand each training day and confirm the displayed load, set and rep targets
>   match what Today serves when that day is selected.

**Build 39 (1.1) — trustworthy PRs/progression, history-aware swaps, flexible rest-pause, and a Watch rest banner:**

> This build tightens the full progression loop. Please focus on cases where last week's performance,
> today's recommendation, and the PB shown in exercise history previously disagreed.
>
> - **PR and “To beat” sanity:** open history for pull-ups and a weighted lift. “To beat” should be a
>   genuinely reachable set that exceeds the displayed estimated 1RM — not an arbitrary jump such as
>   +12.5 kg when you have only done bodyweight. A load you have never lifted before should earn a
>   load PB even when changing reps means it does not beat your estimated-1RM PB.
> - **Weekly progression:** complete every prescribed set, then check the next occurrence of that
>   workout. It should build from what you actually completed. If you leave part of an exercise
>   unfinished, that exercise should hold rather than progressing from incomplete evidence. Please
>   flag any recommendation that goes backwards outside a deliberate deload/backoff.
> - **Exercise swaps remember history:** swap Machine Leg Press to Leg Press (or another exercise you
>   have trained before). The replacement should resume from that exact exercise's latest completed
>   performance instead of returning to its beginner estimate. A previous 200 kg × 6, 6, 8, 8 should
>   produce a recommendation around 200 kg × 7, not 170 kg × 6.
> - **Drop set → rest-pause mid-exercise:** after set 1 or set 2, open the exercise menu and change a
>   drop set to Rest-pause. It should remain available until the third full set is completed, preserve
>   completed work, label the final full-load row **Set**, and label only the two short-rest bursts
>   **R-P**.
> - **Apple Watch while Workout is open:** keep Apple's Workout app frontmost, then tick a set in Werk.
>   The Watch should show Werk's compact rest countdown at the bottom. Tap or pull it up for the full
>   card with next-set progress and ±15s / Skip controls. The full Werk card cannot permanently cover
>   another foreground app, but the banner should now appear at every rest start.

**Build 38 (1.0) — type-your-own is readable again, set counts are yours to change, and the app asks before keeping changes:**

> Three things, all follow-ons from build 37.
>
> - **You can see what you type again (the obvious one):** Today → **Add exercise** → type a name.
>   In build 37 the box looked empty while you typed — the text was there, just invisible. Same bug
>   was on the API-key box in Settings. Both fixed.
> - **Add or drop sets on any exercise, mid-workout:** tap an exercise's name → **Sets**. Works on
>   anything, including a plank you typed in yourself. It only changes today — your programme keeps
>   its own set count. It won't let you go below sets you've already ticked off.
> - **When you finish, it asks whether to keep what you changed.** Do 4 sets where the plan said 3,
>   or add a plank, and the summary at the end offers "keep 4 from now on?" / "add it every week?".
>   Tap it and your programme updates from next session; ignore it and nothing changes. Today's
>   workout is saved either way.
> - **Worth checking it does NOT nag:** finish a workout exactly as prescribed and you should see
>   no "Keep this?" box at all. It should only appear when you genuinely did something different.
> - **Also worth checking:** if you run out of time and leave sets unticked, it should NOT offer to
>   cut that exercise permanently — that's meant to be treated as a short session, not a decision.
>
> Nothing changed about how the muscle map counts your work, so your colours should look the same
> as they did on build 37.

**Build 37 (1.0) — added and swapped exercises now count towards your muscle map:**

> If you added an exercise yourself — a plank, say — it was doing nothing to your muscle map. The
> map only understood movements from the built-in library, so anything you typed in was silently
> thrown away. This build fixes that, and makes the map pay attention to how hard the set actually
> was rather than just counting it.
>
> - **Add a plank and watch your abs light up (the main thing):** Today → **Add exercise** → type
>   "plank" → add it, log a set or two, finish the session, then open **Progress → Lifts**. Your abs
>   (and lower back) should now be coloured on the muscle map. Before this build, nothing happened at
>   all.
> - **Your past planks should come back too:** the app repairs old history on launch, so if you added
>   a plank in the **last 7 days** it should already be showing on the map when you open Progress —
>   no need to log a new one. (The map only ever shows the last 7 days.)
> - **Swapped exercises count properly:** swap an exercise for something else — including typing a
>   movement that isn't in the list — and the map should credit **what you actually did**, not what
>   was originally programmed. Worth checking with a "just for this session" swap.
> - **Longer and heavier holds count for more:** a 60-second plank counts for more than a 30-second
>   one, and a weighted hold more than a bodyweight one. A three-set plank session should push abs
>   into the red on the day and settle back to normal within about two days.
> - **If it can't work out what you typed, it now asks.** Type something deliberately obscure while in
>   aeroplane mode and you should get a **"Which muscle?"** prompt rather than a silent wrong guess.
>   Previously an unrecognised exercise was quietly filed as chest.
> - **Please sanity-check the rest of the map:** the way sets are counted changed under the hood. A
>   normal set of a normal lift should count exactly as before, so your chest/back/legs colours
>   should look unchanged from last week. Shout if anything looks off.

**Build 34 (1.0 🎉) — timed holds, rest-pause, coach review in history, and a big progression/duplicate fix:**

> This is the 1.0 build. A few new things plus an important data fix.
>
> - **Timed exercises (planks, holds, carries):** add a custom "plank" (or swap one in), or let the AI
>   program one, and it's now measured in **seconds**, not reps. On the set row tap **▶** to run a
>   countdown from the target — at 0:00 it logs the hold and starts your rest automatically. You can
>   also add weight to a hold (weighted plank / farmer's carry). Over weeks the hold time climbs, then
>   load is added.
> - **Rest-pause / drop sets:** on any exercise, tap its name → **Technique** to switch between Straight
>   sets, Drop set, and **Rest-pause** (same weight, short 15s bursts). The rests retune automatically.
>   Do it before you start that exercise. The AI also programs rest-pause on some accessory work now.
> - **Coach review in history:** the post-workout AI review is now saved — expand a past workout in
>   **Progress → Workouts** to see it, plus any per-exercise notes you left.
> - **Legs B fix (please check!):** a duplicated-programme bug was making a day (Legs B) revert to an
>   old exercise at frozen starting weights and not progress. This build auto-repairs it on launch —
>   confirm **Legs B shows your real exercises and progressed loads** again, and that everything else
>   still looks right.

**Build 33 (0.3.3) — edit past workouts, swipe-to-delete history, demos keep your music playing:**

> Three things this build: you can now go back and edit a finished workout, the workout-history list
> uses swipe-to-delete, and the exercise how-to animations no longer pause your music or podcast.
>
> - **Edit a past workout:** Progress → **Workouts**, tap a workout to expand it, then **"Edit
>   workout"**. Tick sets you didn't complete at the time, fix a weight / reps / RIR, add a set you
>   performed but never logged, or remove one. Confirm the changes show up in your strength trends and
>   the muscle-heat map. Note: editing history repairs the record only — it should **not** change the
>   weights prescribed for your next workout.
> - **Swipe to delete:** in Progress → Workouts, swipe a workout row left to reveal **Delete** (the
>   always-on trash icon is gone). Confirm the swipe feels natural, only one row opens at a time, and
>   it still asks for confirmation before deleting.
> - **Demos don't duck your audio:** play music or a podcast, then open an exercise's **"How to
>   perform"** animation — your audio should keep playing (it used to pause).

**Build 32 (0.3.3) — how-to animations, smarter rep targets, Health bodyweight sync:**

> Every exercise now has a quick demo. Tap an exercise's name (the one with the ▸ chevron) and choose
> **"How to perform"** for a looping animation plus a short written form guide. Also in this build:
> weekly rep targets no longer go backwards, and your bodyweight now tracks Apple Health on its own.
>
> - **How to perform:** open a few exercises' menus and tap "How to perform" — confirm the clip loops
>   smoothly and the written steps match the movement. Try a spread of lifts (barbell, dumbbell,
>   machine, cable, bodyweight). Flag anything that looks choppy or where the description doesn't match.
> - **Rep targets build on what you actually did:** if last week you beat the target (say the card
>   asked for 11 and you got 14 at the same weight), this week should aim for *more* than 14 — never
>   fewer. Flag any lift where the recommended reps drop below what you logged last time at that weight.
> - **Bodyweight from Health:** weigh in (or edit your weight in Apple Health), then reopen Werk — your
>   bodyweight should update on its own, and bodyweight-based lifts (dips, pull-ups, push-ups, split
>   squats) should reflect it.
> - **AMRAP + PR:** on an AMRAP set that earns a PR, the "AMRAP" label should stay on one line beside
>   the PR badge instead of wrapping onto two.

**Build 31 (0.3.3) — the in-workout AI coach can now change your session:**

> Tap the ✨ button during a workout and talk to your coach. As well as answering questions, it can
> now *propose changes to today's session* — every change shows a confirm card first, nothing happens
> until you tap Apply.
>
> - Ask it to **skip**, **swap**, **lighten/increase the weight**, or **change the number of sets** of
>   an exercise (e.g. "swap the reverse curls, my elbow's sore" or "drop the leg press to 3 sets").
>   Confirm the card matches what you asked and that applying it changes today's card.
> - **Swap, then log a set:** after swapping an exercise, tick its first set — the rest timer and the
>   lock-screen / Dynamic Island Live Activity should now show the exercise you *actually* did, not the
>   one it replaced.
> - **Fixing numbers after ticking:** do more (or fewer) reps than prescribed, tick the set, then
>   correct the number. The corrected value is what gets recorded — and if it now beats your best, the
>   "PR" badge should appear without needing to untick/retick.
> - **Ask for something it can't do** (e.g. "only count the plates on the leg press"): it should
>   explain it can't rather than saying "ok" and quietly doing nothing.
> - **After finishing:** if you left any per-exercise notes, the completion screen may suggest
>   programme changes for future weeks — again, only applied if you tap Apply.
> - Flag anything the coach applies that doesn't match what you asked, or any change that touches sets
>   you'd already logged.

**Build 30 (0.3.2) — day-rotation fix + Health / heat-map polish:**

> The main fix: the Today tab could skip a training day and serve the wrong next workout. It should
> now always advance correctly.
>
> - Day rotation: finish several workouts in a row and confirm Today always serves the *next* day in
>   your split — nothing gets skipped, and a completed day never reads "not trained yet". Training a
>   day twice, or logging a travel session, shouldn't push the rotation ahead.
> - Apple Watch: run a strength workout on your watch, then complete the same session in Werk — Health
>   should show **one** workout (the watch's), not a duplicate. There's a new Settings toggle to stop
>   saving workouts to Health if you'd rather.
> - Progress → Muscle heat: the map now **cools as you recover** — a muscle trained a few days ago
>   reads cooler than one hit today, instead of staying hot for a flat week.
> - Small: the "PR" tag is now a blue horizontal pill, and ticking a set dismisses the keypad so it
>   stops covering the rest-timer bar.

**Build 29 (0.3.1) — audible rest timer:**

> The rest timer now chimes through a live audio session, so it's audible even with the ring
> switch on silent — and it lands at the exact end of the rest.
>
> - Silent switch on, AirPods in, screen locked: the chime should sound in your ears the moment
>   the rest hits zero, with the "Rest complete" banner on the lock screen.
> - Music or a podcast playing: it should keep playing through the rest, with the chime on top.
> - Lock screen ±15s: the chime follows the adjusted end time. Skip: no chime at all.
> - Coming back into the app after a rest already ended should be silent — no late or repeated
>   chimes when switching apps or unlocking.
> - In the app at zero: chime plus haptic, no duplicate notification banner.

**General:**

> - Onboarding: generate a programme and confirm it reflects your equipment and goal.
> - Today: log a workout, edit weights/reps, complete it, and check next week's numbers progressed.
> - Travel sessions: from the day picker tap "Travel / limited gym", pick your equipment, and
>   confirm it's logged for credit but does **not** change your programmed loads.
> - Apple Health: connect it and confirm completed workouts show up in Health.
> - Flag anything that feels off about the AI's exercise picks or the suggested weights.

## 5. App Privacy ("nutrition label") — App Store Connect → App Privacy

This must be completed before external review. What Werk actually does:

- **No accounts, no analytics, no ads, no trackers.**
- Workouts/profile are stored **on-device + your iCloud** (CloudKit) — not collected by us.
- **Apple Health** data (read bodyweight, write workouts) stays on-device — not sent to our servers.
- The only off-device transmission is **AI design**: your training inputs (goal, experience,
  equipment, session length, and free-text injuries/preferences) go to our proxy → Anthropic to
  generate the plan. Not linked to your identity (no account), not retained by us, not used for
  tracking.

**Recommended answers:**
- "Do you or your partners collect data?" → The cleanest honest answer is **Data Not Collected**,
  relying on Apple's real-time-request exception (the AI inputs are sent only to fulfil the
  generation request and aren't retained or linked to identity).
- If you prefer to be conservative/transparent instead, declare **Health & Fitness → Fitness** with
  purpose **App Functionality**, **not linked to identity**, **not used for tracking** — and nothing
  else.
- Either way: **Tracking = No.**

> Verify against Apple's current "Data Collection" definition before submitting — this is guidance,
> not legal advice.

## 6. Steps in App Store Connect

1. Upload build 19+ (`./scripts/release.sh`) — build 18 is already up.
2. TestFlight → **Test Information**: paste the description, set the feedback email + privacy URL.
3. **App Privacy**: complete the questionnaire (section 5).
4. Create an **external group**, add testers by email (or enable a **public link**).
5. Submit the build for **Beta App Review**; once approved, testers get invites.

Export compliance is already declared in the build (`ITSAppUsesNonExemptEncryption = false`), so no
per-build encryption prompt.
