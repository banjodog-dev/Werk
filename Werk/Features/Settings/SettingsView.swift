import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Programme> { $0.isActive }) private var activePrograms: [Programme]

    @State private var apiKey = ""
    @State private var keySaved = KeychainStore.hasAPIKey
    @State private var showDeleteConfirm = false
    @State private var healthConnected = HealthKitManager.shared.canShareWorkouts

    @State private var showExporter = false
    @State private var showImporter = false
    @State private var exportDocument: BackupDocument?
    @State private var pendingRestore: Data?
    @State private var showRestoreConfirm = false
    @State private var backupNote: String?
    @State private var showEditProgramme = false

    var body: some View {
        WerkScreen(title: "Settings") {
            apiKeySection
            healthSection
            backupSection
            if let programme = activePrograms.first { programmeSection(programme) }
            aboutSection
        }
        .confirmationDialog("Delete the current programme and start over?",
                            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete & restart", role: .destructive) { deleteActive() }
            Button("Cancel", role: .cancel) {}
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
            if APIKeyProvider.usingHardcodedKey {
                Label("Using built-in API key", systemImage: "checkmark.shield").foregroundStyle(Theme.accentGradient)
                Text("The key is baked into the app (Secrets.swift). To change it, edit that file and rebuild.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            } else if keySaved {
                Label("Key saved in Keychain", systemImage: "checkmark.shield").foregroundStyle(Theme.accentGradient)
                Button("Remove key", role: .destructive) {
                    KeychainStore.deleteAPIKey(); keySaved = false; apiKey = ""
                }
            } else {
                SecureField("sk-ant-…", text: $apiKey).textFieldStyle(.roundedBorder).foregroundStyle(.black)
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
    }

    private var healthSection: some View {
        CardSection(title: "Apple Health") {
            if !HealthKitManager.shared.isAvailable {
                Text("Not available on this device.").foregroundStyle(Theme.secondaryText)
            } else if healthConnected {
                Label("Completed workouts sync to Apple Health", systemImage: "heart.fill").foregroundStyle(.pink)
            } else {
                Button("Connect Apple Health") {
                    Task {
                        await HealthKitManager.shared.requestAuthorization()
                        healthConnected = HealthKitManager.shared.canShareWorkouts
                    }
                }
                Text("Saves your completed workouts (type and duration) to Health, and can read your bodyweight during setup.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func programmeSection(_ programme: Programme) -> some View {
        CardSection(title: "Active programme") {
            InfoRow(label: "Title", value: programme.title)
            InfoRow(label: "Started", value: programme.startDate.formatted(date: .abbreviated, time: .omitted))
            Button("Edit programme") { showEditProgramme = true }
            Button("Start a new programme", role: .destructive) { showDeleteConfirm = true }
        }
        .sheet(isPresented: $showEditProgramme) { EditProgrammeView(programme: programme) }
    }

    private var aboutSection: some View {
        CardSection(title: "About") {
            InfoRow(label: "App", value: "Werk")
            Text("AI designs your split; a deterministic engine auto-progresses load and reps each week on a build/deload wave.")
                .font(.footnote).foregroundStyle(Theme.secondaryText)
        }
    }

    private func deleteActive() {
        for programme in activePrograms { context.delete(programme) }
        try? context.save()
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
