//
//  HangReportStore.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation
import MetricKit
import OSLog

/// HANG-01: keeps Apple's MetricKit hang reports on the phone so a person can choose to share them.
///
/// Why this exists: EDIT-04d ("the app becomes unresponsive") was never reproduced, and the DEBUG
/// main-thread watchdog compiles out of Release. On an App Store install nobody, the developer
/// included, can read files inside the app, so a freeze in the shipped app left no evidence at all.
/// MetricKit is Apple's own channel: after a hang the system delivers an `MXHangDiagnostic`, with
/// the stuck call stack, on a later launch, in Release builds.
///
/// **Nothing leaves the device unless the person shares it.** No network call, no upload, no
/// identifier added. The report is Apple's JSON, saved verbatim. It holds the hang's duration,
/// the app and OS version, and symbol addresses, but no account data. Sharing is a person's choice
/// through the share sheet (Profile → Share diagnostics), so the App Privacy labels do not change.
final class HangReportStore: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {

    static let shared = HangReportStore(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HangReports", isDirectory: true),
        maxReports: 20
    )

    private let directory: URL
    private let maxReports: Int
    private let lock = NSLock()
    private static let logger = Logger(subsystem: "com.vijaygoyal.xbill", category: "HangReportStore")
    private static let prefix = "hang-"

    init(directory: URL, maxReports: Int) {
        self.directory = directory
        self.maxReports = maxReports
    }

    /// Registers with MetricKit. Call once at launch.
    func start() {
        MXMetricManager.shared.add(self)
    }

    // MARK: MXMetricManagerSubscriber

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for hang in payload.hangDiagnostics ?? [] {
                do {
                    try save(hang.jsonRepresentation(), receivedAt: payload.timeStampEnd)
                } catch {
                    Self.logger.error("could not save hang report: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    // MARK: Storage

    /// Saves one report's JSON exactly as given, then drops the oldest beyond the cap.
    func save(_ json: Data, receivedAt date: Date) throws {
        lock.lock(); defer { lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Milliseconds since 1970, zero-padded, so names sort in time order. The suffix keeps two
        // reports with one timestamp from overwriting each other.
        let millis = String(format: "%015lld", Int64(date.timeIntervalSince1970 * 1000))
        let name = "\(Self.prefix)\(millis)-\(UUID().uuidString.prefix(8)).json"
        try json.write(to: directory.appendingPathComponent(name), options: .atomic)
        for stale in unlockedReportURLs().dropFirst(maxReports) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    /// The saved reports, newest first. Only files this store wrote.
    func reportURLs() -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return unlockedReportURLs()
    }

    private func unlockedReportURLs() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix(Self.prefix) && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    #if DEBUG
    /// UI tests only: a hang cannot be produced on demand, so seed one report to make the Share row
    /// appear. The JSON mirrors MetricKit's top-level shape.
    func seedSampleReportForUITesting() {
        let sample = Data(#"{"hangDuration":"2.4 sec","callStackTree":{"callStacks":[]},"sample":true}"#.utf8)
        try? save(sample, receivedAt: Date())
    }

    /// UI tests only: start from no reports, so the test can prove the Share row stays hidden.
    func removeAllForUITesting() {
        for url in reportURLs() { try? FileManager.default.removeItem(at: url) }
    }
    #endif
}
