import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    @State private var autoExport = AutoExportService.shared
    @State private var showAutoExportFolder = false
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: BackupDocument?
    @State private var pendingRestore: Data?
    @State private var showRestoreConfirm = false
    @State private var backupNote: String?
    @State private var showEditProgramme = false
    @State private var showDesignPreview = false
    @State private var showBaselineReset = false

    var body: some View {
        WerkScreen(title: "Settings") {
            themesSection
            apiKeySection
            healthSection
            restAlertsSection
            if activePrograms.first?.isRebuild == true { RebuildReminderSettings() }
            backupSection
            autoExportSection
            if let programme = activePrograms.first { programmeSection(programme) }
            aboutSection
        }
        .confirmationDialog("Archive the current programme and start over?",
                            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Archive & restart", role: .destructive) { archiveActive() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps your completed workout history and the old programme's load metadata, then opens the questionnaire for a new design.")
        }
        .confirmationDialog(activePrograms.first?.isEssentials == true ? "Refresh Essentials?" : "Regenerate programme with AI?",
                            isPresented: $showRegenConfirm, titleVisibility: .visible) {
            Button("Regenerate", role: .destructive) { regenerate() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(activePrograms.first?.isEssentials == true
                 ? "Starts a fresh Essentials programme from your saved profile, with accessory variety where requested. Archives the current programme and keeps your workout history."
                 : "Builds a fresh split from your saved profile, archives the current programme, and keeps your workout history. The result shows whether Claude or the built-in template was used.")
        }
        .fileExporter(isPresented: $showExporter, document: exportDocument,
                      contentType: .json, defaultFilename: "werk-backup") { result in
            switch result {
            case .success: backupNote = "Backup exported."
            case .failure: backupNote = "Couldn't export the backup. Please try again."
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                pendingRestore = try Data(contentsOf: url)
                showRestoreConfirm = true
            } catch {
                backupNote = "Couldn't open the backup. Please try again."
            }
        }
        .fileImporter(isPresented: $showAutoExportFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                autoExport.selectFolder(url)
                autoExport.request(context: context)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    autoExport.recordError("Couldn't select the folder: \(error.localizedDescription)")
                }
            }
        }
        .confirmationDialog("Restore from this backup?",
                            isPresented: $showRestoreConfirm, titleVisibility: .visible) {
            Button("Replace everything", role: .destructive) {
                if let data = pendingRestore {
                    do { try BackupService.restore(from: data, context: context); backupNote = "Backup restored." }
                    catch { backupNote = "Couldn't restore the backup: \(error.localizedDescription)" }
                }
                pendingRestore = nil
            }
            Button("Cancel", role: .cancel) { pendingRestore = nil }
        } message: {
            Text("This replaces your current programme and all logs with the backup's contents.")
        }
    }

    private var themesSection: some View {
        CardSection(title: "Themes") {
            ForEach(AppTheme.allCases) { option in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        ThemePreferences.shared.selection = option
                    }
                } label: {
                    HStack(spacing: 12) {
                        HStack(spacing: 3) {
                            Circle().fill(option.text)
                            Circle().fill(option == .prism
                                ? AnyShapeStyle(LinearGradient(colors: [option.accent, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                                : AnyShapeStyle(option.accent))
                        }
                        .frame(width: 40, height: 17)
                        .padding(9)
                        .background(option.background, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.cardStroke))
                        Text(option.name).foregroundStyle(Theme.text)
                        Spacer()
                        Image(systemName: Theme.selected == option ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(Theme.selected == option ? Theme.accent : Theme.secondaryText)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(WerkPressStyle())
                .accessibilityLabel(option.name)
                .accessibilityValue(Theme.selected == option ? "Selected" : "Not selected")
                .accessibilityAddTraits(Theme.selected == option ? .isSelected : [])
            }
        }
        .sensoryFeedback(.selection, trigger: Theme.selected)
    }

    private var backupSection: some View {
        CardSection(title: "Backup") {
            Button("Export backup") {
                if let data = BackupService.export(context: context) {
                    exportDocument = BackupDocument(data: data); showExporter = true
                } else {
                    backupNote = "Couldn't create a complete backup. Please try again."
                }
            }
            Button("Restore from backup", role: .destructive) { showImporter = true }
            if let backupNote {
                Text(backupNote).font(.footnote).foregroundStyle(Theme.accent)
            }
            Text("Save your programme + logs to a file, or restore one. iCloud syncs your data across devices. Keep an exported backup for a separate recovery copy.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    private var autoExportSection: some View {
        CardSection(title: "Auto-export") {
            Toggle("Auto-export", isOn: Binding(
                get: { autoExport.enabled },
                set: { enabled in
                    autoExport.enabled = enabled
                    if enabled {
                        if autoExport.folderName.isEmpty || autoExport.needsFolder {
                            showAutoExportFolder = true
                        } else { autoExport.request(context: context) }
                    }
                }
            ))
            .tint(Theme.accent)
            if !autoExport.folderName.isEmpty {
                InfoRow(label: "Folder", value: autoExport.folderName)
            }
            Button(autoExport.folderName.isEmpty ? "Choose folder" : "Change folder") {
                showAutoExportFolder = true
            }
            if autoExport.needsFolder {
                Button("Pick destination again") { showAutoExportFolder = true }
            }
            Button(autoExport.isExporting ? "Exporting…" : "Export now") {
                autoExport.request(context: context)
            }
            .disabled(!autoExport.enabled || autoExport.isExporting || autoExport.folderName.isEmpty)
            if let date = autoExport.lastExport {
                InfoRow(label: "Last export", value: date.formatted(date: .abbreviated, time: .standard))
            } else {
                Text("No automatic export yet.").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            if let error = autoExport.lastError {
                Text(error).font(.footnote).foregroundStyle(Theme.accent)
            }
            Text("Choose an iCloud Drive folder or a vault folder inside iCloud to make your training readable on your Mac. After workouts and when leaving Werk, this replaces werk-backup.json and werk-summary.md. These files include your profile, notes and training history. iCloud controls when they reach your Mac.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    private var apiKeySection: some View {
        CardSection(title: "Anthropic API key") {
            if keySaved {
                // User supplied their own key — it takes precedence over the hosted proxy.
                Label("Using your own key", systemImage: "checkmark.shield").foregroundStyle(Theme.accent)
                Text("AI design calls Anthropic directly with your key (stored in this device's Keychain). Remove it to use Werk's built-in AI service instead.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Remove key", role: .destructive) {
                    KeychainStore.deleteAPIKey(); keySaved = false; apiKey = ""
                }
            } else if APIKeyProvider.usingHostedProxy {
                // Default shipping state — AI works with no key, via the proxy.
                Label("AI runs through Werk's service", systemImage: "checkmark.shield").foregroundStyle(Theme.accent)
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
                .textFieldStyle(.roundedBorder).foregroundStyle(Theme.text).tint(Theme.accent)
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
                .foregroundStyle(Theme.accent)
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
                HStack { ProgressView(); Text(programme.isEssentials ? "Preparing Essentials…" : "Designing with AI…") }
            } else {
                Button(programme.isEssentials ? "Refresh Essentials" : "Regenerate with AI") { showRegenConfirm = true }
                    .disabled(profiles.first == nil)
            }
            if let regenNote {
                Text(regenNote).font(.footnote).foregroundStyle(Theme.accent)
            }
            Button("Reset baseline & PRs") { showBaselineReset = true }
            Text("Review personalised starting loads and start fresh on records. Your workout history stays saved.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            if let date = profiles.first?.baselineResetAt {
                InfoRow(label: "Current baseline", value: "Since \(date.formatted(date: .abbreviated, time: .omitted))")
            }
            Button("Edit programme") { showEditProgramme = true }
            Button("Preview a new design") { showDesignPreview = true }
            Text("Runs the onboarding questionnaire and shows the split it would design — read-only. Never changes your current programme.")
                .font(.caption2).foregroundStyle(Theme.secondaryText)
            Button("Start a new programme", role: .destructive) { showDeleteConfirm = true }
        }
        .sheet(isPresented: $showBaselineReset) { BaselineResetView(programme: programme) }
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

    private func archiveActive() {
        RestActivityController.end()   // starting over abandons any in-progress workout — clear its Live Activity
        for programme in activePrograms { programme.isActive = false }
        try? context.save()
    }

    /// Re-run the designer from the saved profile and replace the active programme, recording
    /// whether Claude or the built-in template produced it — a verifiable, on-demand check.
    private func regenerate() {
        guard var input = profiles.first?.input else {
            regenNote = "No saved profile to regenerate from."
            return
        }
        input.previousExerciseIDs = Set(activePrograms.flatMap { programme in
            programme.sortedDays.flatMap { day in
                day.sortedPrescriptions.filter { !$0.oneOff }.map(\.exerciseID)
            }
        })
        isRegenerating = true
        regenNote = nil
        Task {
            let (blueprint, source) = await ProgrammeDesigner().design(input: input)
            await MainActor.run {
                RestActivityController.end()   // replacing the programme abandons any in-progress workout
                let programme = WorkoutService.insert(blueprint, into: context)
                WorkoutService.seedNewProgrammeLoadsFromHistory(programme, context: context)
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
