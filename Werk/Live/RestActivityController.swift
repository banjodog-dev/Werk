import Foundation
import ActivityKit

/// App-side wrapper around the rest-timer Live Activity (lock screen + Dynamic Island). Safe no-ops
/// when Live Activities are disabled by the user. App target only. Methods are `async` and awaited
/// sequentially (no detached Tasks) to stay clear of Swift 6 Sendable-capture issues.
enum RestActivityController {
    static func start(endDate: Date, total: Int, exercise: String, nextSet: String? = nil) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        await end()   // clear any stale activity before starting a fresh one
        let state = RestActivityAttributes.ContentState(endDate: endDate, total: total, nextSet: nextSet)
        let content = ActivityContent(state: state, staleDate: endDate)
        _ = try? Activity.request(attributes: RestActivityAttributes(exerciseName: exercise), content: content)
    }

    static func update(endDate: Date, total: Int, nextSet: String? = nil) async {
        guard let activity = Activity<RestActivityAttributes>.activities.first else { return }
        let state = RestActivityAttributes.ContentState(endDate: endDate, total: total, nextSet: nextSet)
        await activity.update(ActivityContent(state: state, staleDate: endDate))
    }

    static func end() async {
        for activity in Activity<RestActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Safety net against "stuck" activities: remove any rest activity whose countdown has already
    /// elapsed. Called on every app foreground/launch, independent of the in-memory timer, so an
    /// activity left behind by a backgrounded finish or a force-quit is cleared the moment the app
    /// is next opened — even if `RestTimer` no longer exists.
    static func endIfFinished() async {
        for activity in Activity<RestActivityAttributes>.activities
        where activity.content.state.endDate <= Date() {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Live state of the running activity, if any — used by `RestTimer` to re-sync after the user
    /// adjusted the timer from the lock screen while the app was backgrounded.
    static func liveState() -> RestActivityAttributes.ContentState? {
        Activity<RestActivityAttributes>.activities.first?.content.state
    }
}
