import Foundation
import Dispatch

/// Opt-in baseline diagnostics. Records only fixed stage names and timing/counts.
enum SHCLocalizationDiagnostics {
    static let enabled = ProcessInfo.processInfo.environment["SHC_LOCALIZATION_PROBE"] == "1"

    struct Metric: Sendable {
        var count = 0
        var totalNanoseconds: UInt64 = 0
        var maxNanoseconds: UInt64 = 0

        mutating func add(_ elapsed: UInt64) {
            count += 1
            totalNanoseconds += elapsed
            maxNanoseconds = max(maxNanoseconds, elapsed)
        }
    }

    struct Snapshot: Sendable {
        let metrics: [String: Metric]
        let counters: [String: Int]

        var text: String {
            var lines = ["[SHCLocalizationProbe] cumulative snapshot"]
            for (name, value) in metrics.sorted(by: { $0.key < $1.key }) {
                let total = Double(value.totalNanoseconds) / 1_000_000
                let mean = total / Double(value.count)
                let max = Double(value.maxNanoseconds) / 1_000_000
                lines.append("[SHCLocalizationProbe] \(name) count=\(value.count) totalMs=\(total) meanMs=\(mean) maxMs=\(max)")
            }
            for (name, count) in counters.sorted(by: { $0.key < $1.key }) {
                lines.append("[SHCLocalizationProbe] \(name) count=\(count)")
            }
            return lines.joined(separator: "\n")
        }
    }

    private final class Collector: @unchecked Sendable {
        static let shared = Collector()
        private let lock = NSLock()
        private var metrics: [String: Metric] = [:]
        private var counters: [String: Int] = [:]
        private let queue = DispatchQueue(label: "SwiftHelpCenter.LocalizationProbe", qos: .utility)
        private let timer: DispatchSourceTimer

        private init() {
            timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5), leeway: .seconds(1))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let report = self.snapshot()
                guard !report.metrics.isEmpty else { return }
                print(report.text)
            }
            timer.resume()
        }

        func record(_ name: String, _ elapsed: UInt64) {
            lock.lock()
            defer { lock.unlock() }
            metrics[name, default: Metric()].add(elapsed)
        }

        func count(_ name: String) {
            lock.lock()
            defer { lock.unlock() }
            counters[name, default: 0] += 1
        }

        func snapshot() -> Snapshot {
            lock.lock()
            defer { lock.unlock() }
            return Snapshot(metrics: metrics, counters: counters)
        }
    }

    static func measure<T>(_ name: String, _ operation: () throws -> T) rethrows -> T {
        guard enabled else { return try operation() }
        let collector = Collector.shared
        let start = DispatchTime.now().uptimeNanoseconds
        defer { collector.record(name, DispatchTime.now().uptimeNanoseconds - start) }
        return try operation()
    }

    static func count(_ name: String) {
        guard enabled else { return }
        Collector.shared.count(name)
    }

    static func snapshot() -> Snapshot? {
        guard enabled else { return nil }
        return Collector.shared.snapshot()
    }
}
