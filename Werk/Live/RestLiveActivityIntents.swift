import Foundation
import AppIntents

/// Compiled into app and widget. LiveActivityIntent executes in the app process, so these share
/// the same saved countdown and serial ActivityKit writer as the in-app buttons. The rest ID
/// prevents a delayed tap on an old card from changing a newly started rest.
struct AdjustRestIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Adjust rest time" }
    @Parameter(title: "Seconds") var seconds: Int
    @Parameter(title: "Rest") var restID: String?

    init() {}
    init(seconds: Int, restID: String?) { self.seconds = seconds; self.restID = restID }

    func perform() async throws -> some IntentResult {
        guard let restID else { return .result() }
        await RestActivityController.adjustRest(by: seconds, expectedID: restID)
        return .result()
    }
}

struct SkipRestIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Skip rest" }
    @Parameter(title: "Rest") var restID: String?

    init() {}
    init(restID: String?) { self.restID = restID }

    func perform() async throws -> some IntentResult {
        guard let restID else { return .result() }
        await RestActivityController.clearRest(expectedID: restID)
        return .result()
    }
}
