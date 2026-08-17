import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.openURL) private var openURL
    @Query(filter: #Predicate<Programme> { $0.isActive }) private var activePrograms: [Programme]
    @Query private var profiles: [TrainingProfile]

    @State private var apiKey = ""
    @State private var keySaved = KeychainStore.hasAPIKey
    @State private var showDeleteConfirm = false
    @State private var showRegenConfirm = false
    @State private var isRegenerating = false
    @State private var regenNote: String?
    @State private var healthConnected = HealthKitManager.shared.canShareWorkouts
    @AppStorage(HealthKitManager.savesWorkoutsKey) private var healthSavesWorkouts = true

    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: BackupDocument?
    @State private var pendingRestore: Data?
    @State private var showRestoreConfirm = false
    @State private var backupNote: String?
    @State private var showEditProgramme = false
    @State private var showDesignPreview = false

    var body: some View {
        WerkScreen(title: "Settings") {
            apiKeySection
            healthSection
            restAlertsSection
            backupSection
            if let programme = activePrograms.first { programmeSection(programme) }
            aboutSection
        }
        .confirmationDialog("Delete the current programme and start over?",
                            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete & restart", role: .destructive) { deleteActive() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Regenerate programme with AI?",
                            isPresented: $showRegenConfirm, titleVisibility: .visible) {
            Button("Regenerate", role: .destructive) { regenerate() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Builds a fresh split from your saved profile and replaces the current programme and its logs. Use this to confirm AI design is working — the result shows whether Claude or the built-in template was used.")
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument,
                      contentType: .json, defaultFilename: "werk-backup") { result in
            if case .success = result { backupNote = "Backup exported." }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            guard url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            if let data = try? Data(contentsOf: url) {
                pendingRestore = data
                showRestoreConfirm = true
            }
        }
        .confirmationDialog("Restore from this backup?",
                            isPresented: $showRestoreConfirm, titleVisibility: .visible) {
            Button("Replace everything", role: .destructive) {
                if let data = pendingRestore {
                    do { try BackupService.restore(from: data, context: context); backupNote = "Backup restored." }
                    catch { backupNote = "Couldn't read that backup." }
                }
                pendingRestore = nil
            }
            Button("Cancel", role: .cancel) { pendingRestore = nil }
        } message: {
            Text("This replaces your current programme and all logs with the backup's contents.")
        }
    }

    private var backupSection: some View {
        CardSection(title: "Backup") {
            Button("Export backup") {
                if let data = BackupService.export(context: context) {
                    exportDocument = BackupDocument(data: data); showExporter = true
                }
            }
            Button("Restore from backup", role: .destructive) { showImporter = true }
            if let backupNote {
                Text(backupNote).font(.footnote).foregroundStyle(Theme.accent)
            }
            Text("Save your programme + logs to a file, or restore one. iCloud also backs you up automatically across reinstalls.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    private var apiKeySection: some View {
        CardSection(title: "Anthropic API key") {
            if keySaved {
                // User supplied their own key — it takes precedence over the hosted proxy.
                Label("Using your own key", systemImage: "checkmark.shield").foregroundStyle(Theme.accentGradient)
                Text("AI design calls Anthropic directly with your key (stored in this device's Keychain). Remove it to use Werk's built-in AI service instead.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Remove key", role: .destructive) {
                    KeychainStore.deleteAPIKey(); keySaved = false; apiKey = ""
                }
            } else if APIKeyProvider.usingHostedProxy {
                // Default shipping state — AI works with no key, via the proxy.
                Label("AI runs through Werk's service", systemImage: "checkmark.shield").foregroundStyle(Theme.accentGradient)
                Text("No key needed — AI design works out of the box. Optionally add your own Anthropic key below to use your own account instead.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                keyEntryField
            } else {
                // Neither configured — AI is off until a key is added.
                Text("Add an Anthropic key to enable AI-designed programmes. Without one, Werk uses the built-in best-practice template.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                keyEntryField
            }
        }
    }

    /// Secure entry + save for a user-supplied Anthropic key. Shared by the proxy-default and
    /// no-config states.
    private var keyEntryField: some View {
        VStack(alignment: .leading, spacing: 8) {
            // White, not black — same dark-field/black-text invisibility as the add-exercise field.
            SecureField("sk-ant-…", text: $apiKey)
                .textFieldStyle(.roundedBorder).foregroundStyle(.white).tint(Theme.accent)
            Button("Save key") {
                let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                KeychainStore.saveAPIKey(trimmed); keySaved = true; apiKey = ""
            }
            .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text("Used only to design programmes. Stored locally; never leaves your device except to call api.anthropic.com.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    private var healthSection: some View {
        CardSection(title: "Apple Health") {
            if !HealthKitManager.shared.isAvailable {
                Text("Not available on this device.").foregroundStyle(Theme.secondaryText)
            } else if healthConnected {
                Toggle(isOn: $healthSavesWorkouts) {
                    Label("Save workouts to Health", systemImage: "heart.fill").foregroundStyle(.pink)
                }
                .tint(Theme.accent)
                Text("Werk skips (and cleans up) its own Health entry whenever your Apple Watch recorded the same workout — the watch version has real heart-rate data. Turn this off to never write workouts at all.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Text("Your bodyweight is kept in sync with Health — Werk re-reads your latest weight each time you open the app, so bodyweight and assisted/added-load lifts stay accurate as you gain or lose.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Review Health access") {
                    // Re-runs the permission sheet for any newly added types (e.g. workout read
                    // access, needed to spot watch duplicates). Pull the latest weight right after, in
                    // case bodyweight read was only just granted. No-op if everything's already set.
                    Task {
                        await HealthKitManager.shared.requestAuthorization()
                        await WorkoutService.syncBodyweightFromHealth(context: context)
                    }
                }
                .font(.footnote)
            } else {
                Button("Connect Apple Health") {
                    Task {
                        await HealthKitManager.shared.requestAuthorization()
                        healthConnected = HealthKitManager.shared.canShareWorkouts
                        await WorkoutService.syncBodyweightFromHealth(context: context)
                    }
                }
                Text("Saves your completed workouts (type and duration) to Health, and keeps your bodyweight in sync with your latest Health weight.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private var restAlertsSection: some View {
        CardSection(title: "Rest alerts") {
            Label("Chime and notification", systemImage: "bell.and.waves.left.and.right")
                .foregroundStyle(Theme.accentGradient)
            Text("Werk plays a two-note chime when rest ends and posts the next exercise as a notification fallback. It does not generate a coach voice.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
            Text("If Siri speaks the notification through AirPods, CarPlay or Apple Watch, that is Apple's Announce Notifications setting. It can differ by person and device.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
            Button("Review notification settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    openURL(url)
                }
            }
            .font(.footnote)
        }
    }

    private func programmeSection(_ programme: Programme) -> some View {
        CardSection(title: "Active programme") {
            InfoRow(label: "Title", value: programme.title)
            InfoRow(label: "Started", value: programme.startDate.formatted(date: .abbreviated, time: .omitted))
            InfoRow(label: "Designed by", value: programme.designSource.label)
            if !programme.designNote.isEmpty {
                Text(programme.designNote).font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            if isRegenerating {
                HStack { ProgressView(); Text("Designing with AI…") }
            } else {
                Button("Regenerate with AI") { showRegenConfirm = true }
                    .disabled(profiles.first == nil)
            }
            if let regenNote {
                Text(regenNote).font(.footnote).foregroundStyle(Theme.accent)
            }
            Button("Edit programme") { showEditProgramme = true }
            Button("Preview a new design") { showDesignPreview = true }
            Text("Runs the onboarding questionnaire and shows the split it would design — read-only. Never changes your current programme.")
                .font(.caption2).foregroundStyle(Theme.secondaryText)
            Button("Start a new programme", role: .destructive) { showDeleteConfirm = true }
        }
        .sheet(isPresented: $showEditProgramme) { EditProgrammeView(programme: programme) }
        .sheet(isPresented: $showDesignPreview) { OnboardingQuestionnaire(mode: .preview) }
    }

    private var aboutSection: some View {
        CardSection(title: "About") {
            InfoRow(label: "App", value: "Werk")
            Text("AI designs your split; a deterministic engine auto-progresses load and reps each week on a build/deload wave.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    private func deleteActive() {
        RestActivityController.end()   // deleting the programme abandons any in-progress workout — clear its Live Activity
        for programme in activePrograms { context.delete(programme) }
        try? context.save()
    }

    /// Re-run the designer from the saved profile and replace the active programme, recording
    /// whether Claude or the built-in template produced it — a verifiable, on-demand check.
    private func regenerate() {
        guard let input = profiles.first?.input else {
            regenNote = "No saved profile to regenerate from."
            return
        }
        isRegenerating = true
        regenNote = nil
        Task {
            let (blueprint, source) = await ProgrammeDesigner().design(input: input)
            await MainActor.run {
                RestActivityController.end()   // replacing the programme abandons any in-progress workout
                for programme in activePrograms { context.delete(programme) }
                let programme = WorkoutService.insert(blueprint, into: context)
                programme.applyDesign(source)
                try? context.save()
                switch source {
                case .ai: regenNote = "Regenerated — designed by Claude."
                case .fallback(let reason): regenNote = reason
                }
                isRegenerating = false
            }
        }
    }
}

/// Wraps the backup JSON for `.fileExporter`.
struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
