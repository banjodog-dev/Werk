import SwiftUI
import SwiftData

/// Gates onboarding vs the main tabbed app based on whether an active programme exists.
struct RootView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Programme> { $0.isActive }) private var activePrograms: [Programme]

    private var activeProgramme: Programme? { WorkoutService.preferredProgramme(in: activePrograms) }

    init() { LifecycleLog.log("RootView init") }

    var body: some View {
        Group {
            if let programme = activeProgramme {
                MainTabView(programme: programme).id(programme.uuid)
            } else {
                OnboardingView()
            }
        }
        .monospacedDigit()
        .tint(Theme.isAtelier ? Theme.ink : Theme.accent)
        .onChange(of: Theme.selected) { NavBarStyle.apply() }
        .preferredColorScheme(Theme.colorScheme)
        .background { RebuildReminderCoordinator() }
        .onOpenURL { url in
            if url.scheme == "werk", url.host == "rest" || url.host == "today" {
                NotificationNavigation.shared.workoutRequest += 1
            }
        }
        .onAppear { LifecycleLog.log("RootView appear") }
        .onDisappear { LifecycleLog.log("RootView disappear") }
        .task(id: activeProgramme?.uuid) {
            // nil here means the onboarding branch replaced the whole tab view.
            LifecycleLog.log("RootView programme \(activeProgramme?.uuid ?? "nil") (\(activePrograms.count) active)")
            // One-time backfill for programmes created before the load-model rework.
            if let programme = activeProgramme {
                WorkoutService.migrateLoadModel(programme, context: context)
                WorkoutService.normalizeImplementCounts(programme, context: context)
                WorkoutService.normalizeIncrements(programme, context: context)
                // Repairs exercises swapped under the old cold-start-only path, including an
                // already-materialised slot when no real set has been logged yet.
                if !programme.isRebuild { WorkoutService.resumeEstimatedLoadsFromHistory(programme, context: context) }
                // Correct a Block 2+ opening week that was already staged by the retired blanket
                // percentage bump. Open, untouched sessions are rebuilt with demonstrated seeds.
                if !programme.isRebuild { WorkoutService.repairOpenLegacyNewBlockSeedIfNeeded(programme, context: context) }
                WorkoutService.normalizeDayCount(programme, context: context)
                // AI days once stored template keys ("fullBodyA") as titles; fix days + sessions.
                WorkoutService.repairDayNames(context: context)
                WorkoutService.pruneOrphanedSessions(programme, context: context)
                WorkoutService.backfillMuscleAttribution(programme, context: context)
            }
        }
        #if DEBUG
        .onAppear { DebugSeed.seedIfRequested(context: context, existing: activePrograms) }
        #endif
    }
}

struct MainTabView: View {
    let programme: Programme
    @State private var containerWidth: CGFloat = 0
    @State private var navigation = NotificationNavigation.shared
    @State private var selection: Int = {
        #if DEBUG
        return min(max(DebugSeed.initialTab, 0), 2)
        #else
        return 0
        #endif
    }()

    init(programme: Programme) {
        self.programme = programme
        LifecycleLog.log("MainTabView init")
    }

    var body: some View {
        TabView(selection: $selection) {
            TodayView(programme: programme)
                .tabItem { Label("Train", systemImage: "figure.strengthtraining.traditional") }.tag(0)
            ProgrammeView(programme: programme)
                .tabItem { Label("Block", systemImage: "calendar") }.tag(1)
            HistoryView(programme: programme)
                .tabItem { Label("Log", systemImage: "list.bullet.rectangle.portrait") }.tag(2)
        }
        // Keep the same wash behind the native bars during tab changes.
        .background { if Theme.isBento { ThemeCanvas() } }
        // A scroll in either split pane must not resize the shared tab bar/safe area.
        .tabBarMinimizeBehavior(
            WerkLayout.columnCount(forContainerWidth: containerWidth) == 2 ? .never : .automatic)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .onChange(of: navigation.workoutRequest, initial: true) { _, value in
            if value > 0 { selection = 0 }
        }
        .onAppear { LifecycleLog.log("MainTabView appear") }
        .onDisappear { LifecycleLog.log("MainTabView disappear") }
    }
}
