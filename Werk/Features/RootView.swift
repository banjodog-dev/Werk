import SwiftUI
import SwiftData

/// Gates onboarding vs the main tabbed app based on whether an active programme exists.
struct RootView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Programme> { $0.isActive }) private var activePrograms: [Programme]

    var body: some View {
        Group {
            if let programme = activePrograms.first {
                MainTabView(programme: programme)
            } else {
                OnboardingView()
            }
        }
        .tint(Theme.accent)
        .onChange(of: Theme.selected) { NavBarStyle.apply() }
        .preferredColorScheme(Theme.colorScheme)
        .task(id: activePrograms.first?.uuid) {
            // One-time backfill for programmes created before the load-model rework.
            if let programme = activePrograms.first {
                WorkoutService.migrateLoadModel(programme, context: context)
                WorkoutService.normalizeImplementCounts(programme, context: context)
                WorkoutService.normalizeIncrements(programme, context: context)
                // Repairs exercises swapped under the old cold-start-only path, including an
                // already-materialised slot when no real set has been logged yet.
                WorkoutService.resumeEstimatedLoadsFromHistory(programme, context: context)
                // Correct a Block 2+ opening week that was already staged by the retired blanket
                // percentage bump. Open, untouched sessions are rebuilt with demonstrated seeds.
                WorkoutService.repairOpenLegacyNewBlockSeedIfNeeded(programme, context: context)
                WorkoutService.normalizeDayCount(programme, context: context)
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
    @State private var selection: Int = {
        #if DEBUG
        return DebugSeed.initialTab
        #else
        return 0
        #endif
    }()

    var body: some View {
        TabView(selection: $selection) {
            TodayView(programme: programme)
                .tabItem { Label("Today", systemImage: "figure.strengthtraining.traditional") }.tag(0)
            ProgrammeView(programme: programme)
                .tabItem { Label("Programme", systemImage: "calendar") }.tag(1)
            HistoryView(programme: programme)
                .tabItem { Label("Progress", systemImage: "chart.line.uptrend.xyaxis") }.tag(2)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(3)
        }
    }
}
