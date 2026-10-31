import Foundation
import SwiftData
import Observation
import UIKit

/// Device-local destination permission and status; intentionally independent of CloudKit.
@MainActor @Observable
final class AutoExportService {
    static let shared = AutoExportService()
    private let defaults = UserDefaults.standard
    private static let prefix = "autoExport."
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.prefix + "enabled") }
    }
    private(set) var folderName: String
    private(set) var lastExport: Date?
    private(set) var lastError: String?
    private(set) var needsFolder = false
    private(set) var isExporting = false
    private var pending: Task<Void, Never>?
    private var lastStarted = Date.distantPast
    private var destinationRevision = 0
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var exportAgain = false

    private init() {
        enabled = defaults.bool(forKey: Self.prefix + "enabled")
        folderName = defaults.string(forKey: Self.prefix + "folderName") ?? ""
        lastExport = defaults.object(forKey: Self.prefix + "lastExport") as? Date
        lastError = defaults.string(forKey: Self.prefix + "lastError")
    }

    func recordError(_ message: String?) {
        lastError = message
        defaults.set(message, forKey: Self.prefix + "lastError")
    }

    func selectFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard scoped else { recordError("Folder access was denied. Please pick the folder again."); return }
        do {
            // iOS document-picker bookmarks carry security scope implicitly; .withSecurityScope is macOS-only.
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults.set(bookmark, forKey: Self.prefix + "bookmark")
            folderName = url.lastPathComponent
            defaults.set(folderName, forKey: Self.prefix + "folderName")
            destinationRevision += 1
            needsFolder = false
            enabled = true
            recordError(nil)
        } catch { recordError("Couldn't save folder permission: \(error.localizedDescription)") }
    }

    /// Coalesce triggers and enforce a five-second minimum interval, including manual exports.
    func request(context: ModelContext) {
        guard enabled else { return }
        if isExporting { exportAgain = true; return }
        guard pending == nil else { return }
        // Cover the debounce interval too, so an inactive → background transition can finish its write.
        if backgroundID == .invalid {
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Werk auto-export") { [weak self] in
                Task { @MainActor in self?.endBackgroundTime() }
            }
        }
        let delay = max(0, 5 - Date().timeIntervalSince(lastStarted))
        pending = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self else { return }
            self.pending = nil
            if self.enabled { await self.export(context: context) }
            self.endBackgroundTime()
            if self.exportAgain {
                self.exportAgain = false
                self.request(context: context)
            }
        }
    }

    private func endBackgroundTime() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    private func export(context: ModelContext) async {
        guard let bookmark = defaults.data(forKey: Self.prefix + "bookmark") else {
            needsFolder = true
            recordError("Choose a destination folder to enable auto-export.")
            return
        }
        isExporting = true
        lastStarted = Date()
        let revision = destinationRevision
        defer { isExporting = false }
        guard let data = BackupService.export(context: context) else {
            recordError("Couldn't create a complete backup.")
            return
        }
        let programmes = (try? context.fetch(FetchDescriptor<Programme>())) ?? []
        let programme = programmes.filter(\.isActive).sorted { $0.uuid < $1.uuid }.first
        let week = programme.map { WorkoutService.nextUp(for: $0, context: context).week }
        let block = programme.flatMap { p in week.map { p.position(week: $0).blockNumber } }
        let result = await Task.detached(priority: .utility) {
            Self.write(bookmark: bookmark, data: data, week: week, block: block)
        }.value
        guard revision == destinationRevision else { return }
        switch result {
        case .success:
            lastExport = Date()
            defaults.set(lastExport, forKey: Self.prefix + "lastExport")
            needsFolder = false
            recordError(nil)
        case .repick:
            needsFolder = true
            recordError("Folder permission expired or is unavailable. Please pick the destination folder again.")
        case .failure(let message): recordError("Auto-export failed: \(message)")
        }
    }

    private nonisolated static func write(bookmark: Data, data: Data, week: Int?, block: Int?) -> WriteResult {
        do {
            var stale = false
            let folder = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale else { return .repick }
            guard folder.startAccessingSecurityScopedResource() else { return .repick }
            defer { folder.stopAccessingSecurityScopedResource() }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let snapshot = try decoder.decode(BackupService.BackupFile.self, from: data)
            let summary = Data(TrainingSummary.generate(snapshot, week: week, block: block).utf8)
            // Coordinate with iCloud / document providers. Each replacement is atomic; the pair isn't a transaction.
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var writeError: Error?
            coordinator.coordinate(writingItemAt: folder, options: .forMerging, error: &coordinationError) { destination in
                do {
                    try data.write(to: destination.appendingPathComponent("werk-backup.json"), options: .atomic)
                    try summary.write(to: destination.appendingPathComponent("werk-summary.md"), options: .atomic)
                } catch { writeError = error }
            }
            if let coordinationError { throw coordinationError }
            if let writeError { throw writeError }
            return .success
        } catch { return .failure(error.localizedDescription) }
    }

    private enum WriteResult: Sendable {
        case success, repick, failure(String)
    }
}
