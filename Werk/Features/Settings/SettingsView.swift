import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Programme> { $0.isActive }) private var activePrograms: [Programme]

    @State private var apiKey = ""
    @State private var keySaved = KeychainStore.hasAPIKey
    @State private var showDeleteConfirm = false
    @State private var healthConnected = HealthKitManager.shared.canShareWorkouts

    var body: some View {
        WerkScreen(title: "Settings") {
            apiKeySection
            healthSection
            if let programme = activePrograms.first { programmeSection(programme) }
            aboutSection
        }
        .confirmationDialog("Delete the current programme and start over?",
                            isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete & restart", role: .destructive) { deleteActive() }
            Button("Cancel", role: .cancel) {}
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
            Button("Start a new programme", role: .destructive) { showDeleteConfirm = true }
        }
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
