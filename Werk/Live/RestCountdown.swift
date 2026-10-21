import Foundation

/// Saved on this device so a running rest survives leaving Today or relaunching the app, even
/// with Live Activities disabled. The app and interactive intents use the same countdown.
struct RestCountdown: Codable, Equatable, Sendable {
    let workoutID: String
    var state: RestActivityAttributes.ContentState

    var id: String? { state.restID }

    mutating func updateClock(elapsedStart: Date, pausedAt: Date?, now: Date = Date()) {
        if let previousPause = state.pausedAt, pausedAt == nil, let end = state.restEnd {
            state.restEnd = end.addingTimeInterval(max(0, now.timeIntervalSince(previousPause)))
        }
        if state.pausedAt == nil, pausedAt != nil {
            // Invalidate controls already delivered to the lock screen before the pause.
            state.restID = UUID().uuidString
        }
        state.elapsedStart = elapsedStart
        state.pausedAt = pausedAt
    }

    /// Both in-app and lock-screen controls leave at least one second; expired rests never restart.
    mutating func adjust(by seconds: Int, now: Date = Date()) -> Bool {
        guard !state.isPaused, let end = state.restEnd, end > now else { return false }
        let newEnd = max(now.addingTimeInterval(1), end.addingTimeInterval(Double(seconds)))
        let change = newEnd.timeIntervalSince(end)
        state.restEnd = newEnd
        state.restTotal = max(1, state.restTotal + Int(change.rounded()))
        return true
    }
}

@MainActor
enum RestCountdownStore {
    private static let key = "activeRestCountdown.v1"

    static var current: RestCountdown? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(RestCountdown.self, from: data)
    }

    static func save(_ value: RestCountdown?) {
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        } else { UserDefaults.standard.removeObject(forKey: key) }
        NotificationCenter.default.post(name: .werkRestStateChanged, object: nil)
    }
}

extension Notification.Name {
    static let werkRestStateChanged = Notification.Name("werk.rest.stateChanged")
}
