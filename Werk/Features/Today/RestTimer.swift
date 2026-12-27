import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// One device-wide timer survives tab/view changes. Its saved countdown is also the source used by
/// lock-screen/Watch controls, and survives a relaunch even when Live Activities are disabled.
@MainActor @Observable
final class RestTimer {
    struct Audio {
        var begin: @MainActor () -> Void
        var finish: @MainActor () -> Void
        var cancel: @MainActor () -> Void
        static let live = Audio(begin: RestChime.begin, finish: RestChime.finish, cancel: RestChime.cancel)
    }

    static let shared = RestTimer()
    private(set) var remaining = 0
    private(set) var total = 0
    private(set) var isActive = false
    private(set) var isPaused = false
    private(set) var exerciseName = ""
    private(set) var exerciseOrder: Int?
    private(set) var sourceSetIndex: Int?
    private(set) var nextPreview: String?
    @ObservationIgnored private var workoutID: String?
    private(set) var restID: String?
    @ObservationIgnored private(set) var endDate: Date?
    @ObservationIgnored var onCountdownChange: (() -> Void)?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private let audio: Audio
    @ObservationIgnored nonisolated(unsafe) private var observer: NSObjectProtocol?

    init(audio: Audio = .live) {
        self.audio = audio
        observer = NotificationCenter.default.addObserver(forName: .werkRestStateChanged,
            object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resync(reviveAudio: false) }
            }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func bind(to workoutID: String?) {
        if let saved = RestCountdownStore.current, saved.workoutID != workoutID {
            RestActivityController.clearRest(expectedID: saved.id)
        }
        self.workoutID = workoutID
        resync()
    }

    func belongs(to workoutID: String?) -> Bool { self.workoutID == workoutID }

    func start(seconds: Int, exerciseName: String, order: Int? = nil, sourceSetIndex: Int? = nil,
               nextSet: String? = nil, nextExercise: String = "", nextSetLabel: String? = nil) {
        guard seconds > 0, let workoutID else { skip(); return }
        var state = RestActivityAttributes.ContentState()
        state.beginRest(end: Date().addingTimeInterval(Double(seconds)), total: seconds,
                        restExercise: exerciseName, nextSet: nextSet,
                        workingExercise: nextExercise, workingSetLabel: nextSetLabel)
        state.restID = UUID().uuidString
        state.restOrder = order
        state.restSetIndex = sourceSetIndex
        RestActivityController.install(RestCountdown(workoutID: workoutID, state: state), alert: true)
    }

    func add(_ delta: Int) {
        guard isActive, !isPaused else { return }
        RestActivityController.adjustRest(by: delta, expectedID: restID)
    }

    func skip() {
        guard isActive else { return }
        finish(playAlert: false)
    }

    /// Reconcile from the durable snapshot after an intent, a tab return or an app relaunch.
    /// Absence of a Live Activity is never interpreted as an instruction to stop the timer.
    func resync(reviveAudio: Bool = true) {
        defer { onCountdownChange?() }
        guard let saved = RestCountdownStore.current, saved.workoutID == workoutID,
              let end = saved.state.restEnd else {
            if isActive { clearLocal(); audio.cancel() }
            return
        }
        guard end > (saved.state.pausedAt ?? Date()) else {
            clearLocal()
            RestActivityController.clearRest(expectedID: saved.id)
            audio.cancel()   // the notification already alerted; no ghost chime on return
            return
        }
        let starting = !isActive || isPaused
        restID = saved.id
        endDate = end
        total = max(1, saved.state.restTotal)
        exerciseName = saved.state.restExercise ?? ""
        exerciseOrder = saved.state.restOrder
        sourceSetIndex = saved.state.restSetIndex
        nextPreview = saved.state.nextSet
        isActive = true
        isPaused = saved.state.isPaused
        remaining = max(0, Int(ceil(end.timeIntervalSince(saved.state.pausedAt ?? Date()))))
        if isPaused {
            ticker?.invalidate(); ticker = nil
            audio.cancel()
            return
        }
        if ticker == nil { startTicker() }
        if starting || reviveAudio { audio.begin() }
    }

    private func startTicker() {
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    func tick(now: Date = Date()) {
        guard !isPaused, let end = endDate else { return }
        let seconds = Int(ceil(end.timeIntervalSince(now)))
        if seconds <= 0 {
            finish(playAlert: end.timeIntervalSince(now) > -2)
        } else if seconds != remaining { remaining = seconds }
    }

    private func clearLocal() {
        ticker?.invalidate(); ticker = nil
        endDate = nil; restID = nil
        isActive = false; isPaused = false; remaining = 0; total = 0
        exerciseName = ""; exerciseOrder = nil; sourceSetIndex = nil; nextPreview = nil
    }

    private func finish(playAlert: Bool) {
        defer { onCountdownChange?() }
        let id = restID
        clearLocal()   // the store-change callback must not treat our own finish as a second skip
        #if canImport(UIKit)
        let inForeground = UIApplication.shared.applicationState == .active
        #else
        let inForeground = true
        #endif
        if playAlert {
            RestActivityController.announceGo(expectedID: id, cancelNotification: inForeground)
        } else {
            RestActivityController.clearRest(expectedID: id, cancelNotification: true)
        }
        if playAlert {
            audio.finish()
            #if canImport(UIKit)
            if inForeground { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            #endif
        } else { audio.cancel() }
    }

    var remainingFraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(remaining) / Double(total)))
    }

    func remainingFraction(at now: Date) -> Double {
        guard !isPaused, let endDate else { return remainingFraction }
        guard total > 0 else { return 0 }
        return min(1, max(0, endDate.timeIntervalSince(now) / Double(total)))
    }

    var label: String { String(format: "%d:%02d", remaining / 60, remaining % 60) }
}
