import ComposableArchitecture
import Foundation
import MetricKit
import os

/// The app's black box: the newest lines for the Diagnostics screen, and every line appended and flushed to
/// `Documents/diagnostics.log` (rotated to `diagnostics.prev.log` at ~200 KB) so a crash keeps the last lines. Also sent to os.Logger.
struct DiagnosticsLog: Sendable {
    var record: @Sendable (String) -> Void
    var entries: @Sendable () -> [String]

    static let maxFileBytes = 200_000
    static let cleanExitName = "clean-exit.marker"
    static let previousRunName = "previous-run.log"
    static let previousRunLimit = 200
    static var fileURL: URL { URL.documentsDirectory.appending(path: "diagnostics.log") }
    private static let logger = Logger(subsystem: "com.hyperhumans.lighttablemobile", category: "app")

    static var availableMB: Int { Int(os_proc_available_memory()) / 1_000_000 }

    static func make(file: URL? = nil, withMemory: Bool = false) -> DiagnosticsLog {
        let lines = LockIsolated<[String]>([])
        return DiagnosticsLog(
            record: { text in
                let stamp = Date.now.formatted(.iso8601.dateSeparator(.dash).timeSeparator(.colon))
                let line = "\(stamp) \(text)" + (withMemory ? " [avail \(availableMB) MB]" : "")
                logger.notice("\(line, privacy: .public)")
                lines.withValue {
                    $0.append(line); if $0.count > 50 { $0.removeFirst() }
                    if let file { append(line, to: file) }
                }
            },
            entries: { lines.value })
    }

    /// Called inside the lock, so writes are serialised. Flushed per line.
    private static func append(_ line: String, to file: URL) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size > maxFileBytes {
            let previous = file.deletingLastPathComponent().appending(path: "diagnostics.prev.log")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: file, to: previous)
        }
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
        try? handle.synchronize()
    }

    /// Writes the launch header and reports whether the previous run left the clean-exit marker (a missing one means a crash or jetsam).
    @discardableResult
    static func beginLaunch(_ log: DiagnosticsLog, folder: URL = .documentsDirectory, defaults: UserDefaults = .standard,
                            device: String, system: String, memoryBytes: UInt64, build: String) -> Bool {
        keepPreviousRun(folder: folder)
        let marker = folder.appending(path: cleanExitName)
        let wasClean = FileManager.default.fileExists(atPath: marker.path)
        try? FileManager.default.removeItem(at: marker)
        let count = defaults.integer(forKey: "launchCount") + 1
        defaults.set(count, forKey: "launchCount")
        log.record("=== launch #\(count) build \(build), \(device), iOS \(system), RAM \(memoryBytes / 1_000_000) MB")
        log.record(count == 1 ? "previous run: none" : wasClean ? "previous run ended cleanly" : "previous run did NOT end cleanly (crash or killed in the foreground)")
        return wasClean
    }

    /// The last run's lines (from its launch header, at most `previousRunLimit`) copied aside before this run writes
    /// any, so a long run that rotates the log twice still leaves the run that crashed readable.
    static func keepPreviousRun(folder: URL) {
        let text = ["diagnostics.prev.log", "diagnostics.log"]
            .compactMap { try? String(contentsOf: folder.appending(path: $0), encoding: .utf8) }.joined()
        let lines = text.split(separator: "\n").map(String.init)
        let run = lines.lastIndex { $0.contains("=== launch") }.map { lines[$0...] } ?? lines[...]
        guard !run.isEmpty else { return }
        try? run.suffix(previousRunLimit).joined(separator: "\n").write(to: folder.appending(path: previousRunName), atomically: true, encoding: .utf8)
    }

    static func previousRun(folder: URL = .documentsDirectory) -> [String] {
        (try? String(contentsOf: folder.appending(path: previousRunName), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }

    static func markCleanExit(folder: URL = .documentsDirectory) {
        FileManager.default.createFile(atPath: folder.appending(path: cleanExitName).path, contents: Data())
    }

    static func clearCleanExit(folder: URL = .documentsDirectory) {
        try? FileManager.default.removeItem(at: folder.appending(path: cleanExitName))
    }
}

/// Writes MetricKit crash, hang and memory diagnostics to `Documents/metrickit/` when the system delivers them (a day or so late).
final class MetricsSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = MetricsSubscriber()
    private let folder = URL.documentsDirectory.appending(path: "metrickit", directoryHint: .isDirectory)

    func start() { MXMetricManager.shared.add(self) }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { save(payload.jsonRepresentation(), kind: "diagnostic") }
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads { save(payload.jsonRepresentation(), kind: "metric") }
    }

    private func save(_ json: Data, kind: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.iso8601.dateSeparator(.dash).timeSeparator(.omitted)).replacingOccurrences(of: ":", with: "")
        try? json.write(to: folder.appending(path: "\(stamp)-\(kind)-\(UUID().uuidString.prefix(6)).json"), options: .atomic)
        DiagnosticsLog.liveValue.record("MetricKit \(kind) payload saved (\(json.count) bytes)")
    }
}

/// Samples the app's footprint (what jetsam weighs) and its lowest available memory while it runs, for one export.
final class PeakMemory: @unchecked Sendable {
    private struct Reading { var peak: UInt64 = 0; var lowestAvailable = Int.max }
    private let reading = OSAllocatedUnfairLock(initialState: Reading())
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.hyperhumans.lighttablemobile.peak", qos: .utility))

    init(every interval: DispatchTimeInterval = .milliseconds(5)) {
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler { [reading] in
            let footprint = Self.footprint()
            let available = Int(os_proc_available_memory())
            reading.withLock {
                $0.peak = max($0.peak, footprint)
                if available > 0 { $0.lowestAvailable = min($0.lowestAvailable, available) }
            }
        }
        timer.resume()
    }

    deinit { timer.cancel() }

    /// Stops sampling; the highest footprint seen and the lowest available memory (nil where the system gives none).
    func stop() -> (peakMB: Int, lowestAvailableMB: Int?) {
        timer.cancel()
        let now = Self.footprint()
        return reading.withLock {
            (Int(max($0.peak, now)) / 1_000_000, $0.lowestAvailable == .max ? nil : $0.lowestAvailable / 1_000_000)
        }
    }

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
