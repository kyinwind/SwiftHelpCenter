import Foundation
import Dispatch
import Testing
@testable import SwiftHelpCenter

/// Opt-in microbenchmark; does not change global language configuration.
/// Run with SHC_LOCALIZATION_BENCHMARK=1 and optionally SHC_LOCALIZATION_PROBE=1.
@Test("Localization warm lookup microbenchmark")
func localizationWarmLookupBenchmark() {
    guard ProcessInfo.processInfo.environment["SHC_LOCALIZATION_BENCHMARK"] == "1" else { return }

    // Package resources, independent of the host App's Bundle.main.
    let key = SwiftHelpCenterL10n.helpCenterTitle
    let coldStart = DispatchTime.now().uptimeNanoseconds
    let expected = packageL(key)
    let coldMs = Double(DispatchTime.now().uptimeNanoseconds - coldStart) / 1_000_000
    #expect(!expected.isEmpty)

    let iterations = 1_000
    var samples: [Double] = []
    samples.reserveCapacity(iterations)
    for _ in 0..<iterations {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = packageL(key)
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        #expect(result == expected)
    }
    let sorted = samples.sorted()
    let mean = samples.reduce(0, +) / Double(iterations)
    let p95 = sorted[Int(ceil(Double(iterations) * 0.95)) - 1]
    print("[SHCLocalizationBenchmark] package lookup iterations=\(iterations) firstMs=\(coldMs) meanMs=\(mean) p95Ms=\(p95) maxMs=\(sorted.last ?? 0)")
    if let snapshot = SHCLocalizationDiagnostics.snapshot() {
        print(snapshot.text)
    }
}
