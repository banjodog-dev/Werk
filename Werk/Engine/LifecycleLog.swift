import Foundation
import CoreData
import os

/// A tiny lifecycle trace that ships in Release/TestFlight builds, so a UI reset that only happens on
/// device can be diagnosed from a shared file. Lines go to Application Support/Diagnostics/lifecycle.log
/// (newest ~2000 kept) and are mirrored to os_log (subsystem com.werk, category lifecycle). Callable
/// from any thread: the caller only stamps the time; formatting and file I/O run on one serial queue.
enum LifecycleLog {
    static let maxLines = 2000

    static let fileURL = URL.applicationSupportDirectory
        .appending(path: "Diagnostics", directoryHint: .isDirectory)
        .appending(path: "lifecycle.log")

    private static let logger = Logger(subsystem: "com.werk", category: "lifecycle")
    private static let queue = DispatchQueue(label: "com.werk.lifecycle-log", qos: .utility)
    /// Lines in the file; nil until counted. Only touched on `queue`.
    nonisolated(unsafe) private static var lineCount: Int?
    /// Only used on `queue`.
    nonisolated(unsafe) private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func log(_ message: String) {
        let now = Date()
        logger.log("\(message, privacy: .public)")
        queue.async { append("\(formatter.string(from: now)) \(message)\n") }
    }

    /// Logs the launch and starts mirroring Core Data remote-change notifications (CloudKit imports).
    static func start() {
        let info = Bundle.main.infoDictionary
        log("launch \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")), \(ProcessInfo.processInfo.operatingSystemVersionString)")
        _ = remoteChangeObserver
    }

    static func clear() {
        queue.async {
            try? FileManager.default.removeItem(at: fileURL)
            lineCount = 0
        }
        log("log cleared")
    }

    private static let remoteChangeObserver: Void = {
        _ = NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange,
                                                   object: nil, queue: nil) { note in
            LifecycleLog.log("NSPersistentStoreRemoteChange \((note.userInfo?["storeURL"] as? URL)?.lastPathComponent ?? "")")
        }
    }()

    private static func append(_ line: String) {
        if lineCount == nil {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            lineCount = (try? Data(contentsOf: fileURL))?.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } ?? 0
        }
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL)   // no file yet (first line, or just cleared)
        }
        let count = (lineCount ?? 0) + 1
        lineCount = count
        // Trim in batches so a normal append never rewrites the file.
        if count > maxLines + maxLines / 10 { trim() }
    }

    private static func trim() {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        let kept = text.split(separator: "\n").suffix(maxLines)
        try? (kept.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        lineCount = kept.count
    }
}
