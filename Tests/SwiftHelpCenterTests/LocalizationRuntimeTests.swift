import Foundation
import Dispatch
import Testing
@testable import SwiftHelpCenter

@Suite("Localization resource cache")
struct LocalizationRuntimeTests {
    private struct Fixture {
        let root: URL
        let bundle: Bundle
        let suite: String
        let defaults: UserDefaults

        init(prefix: String) throws {
            let id = UUID().uuidString
            root = FileManager.default.temporaryDirectory.appendingPathComponent("SHC-\(id).bundle")
            suite = "SHCLocalizationTests.\(id)"
            defaults = try #require(UserDefaults(suiteName: suite))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let info: [String: String] = [
                "CFBundleIdentifier": "test.shc.\(id)",
                "CFBundleName": "LocalizationFixture",
                "CFBundlePackageType": "BNDL",
                "CFBundleDevelopmentRegion": "en",
                "CFBundleVersion": "1"
            ]
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: root.appendingPathComponent("Info.plist"))
            for (language, marker) in [("en", "EN"), ("zh-hans", "ZH")] {
                let directory = root.appendingPathComponent("\(language).lproj")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let strings = "\"title\" = \"\(prefix)-\(marker)\";\n\"message\" = \"%@ %d %%\";\n"
                try strings.write(to: directory.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
                try "\"title\" = \"\(prefix)-\(marker)-Other\";\n".write(
                    to: directory.appendingPathComponent("Other.strings"), atomically: true, encoding: .utf8
                )
            }
            bundle = try #require(Bundle(path: root.path))
            defaults.set("english", forKey: "language")
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        func runtime(capacity: Int = 64) -> SHCLocalizationRuntime {
            SHCLocalizationRuntime(userDefaults: defaults, storageKey: "language", defaultBundle: bundle, capacity: capacity)
        }
    }

    @Test("Warm lookup, language/table/bundle isolation and external defaults updates")
    func cacheIsolation() throws {
        let first = try Fixture(prefix: "A")
        defer { first.cleanup() }
        let second = try Fixture(prefix: "B")
        defer { second.cleanup() }
        let runtime = first.runtime()
        #expect(runtime.localizedString("title") == "A-EN")
        #expect(runtime.cachedResourceCount == 1)
        for _ in 0..<50 {
            #expect(runtime.localizedString("title") == "A-EN")
        }
        #expect(runtime.cachedResourceCount == 1)
        #expect(runtime.localizedString("missing-key") == "missing-key")
        #expect(runtime.localizedString("title", tableName: "Other") == "A-EN-Other")
        #expect(runtime.localizedString("title", bundle: second.bundle) == "B-EN")
        #expect(runtime.cachedResourceCount == 3)

        first.defaults.set("zhHans", forKey: "language")
        #expect(runtime.selectedLanguage == .zhHans)
        #expect(runtime.localizedString("title") == "A-ZH")
        runtime.selectedLanguage = .english
        #expect(first.defaults.string(forKey: "language") == "english")
        #expect(runtime.localizedString("title") == "A-EN")
    }

    @Test("Configure invalidates cached resources and changes configuration")
    func reconfiguration() throws {
        let first = try Fixture(prefix: "A")
        defer { first.cleanup() }
        let second = try Fixture(prefix: "B")
        defer { second.cleanup() }
        let runtime = first.runtime()
        #expect(runtime.localizedString("title") == "A-EN")
        second.defaults.set("zhHans", forKey: "alternate")
        runtime.configure(userDefaults: second.defaults, storageKey: "alternate", defaultBundle: second.bundle)
        #expect(runtime.cachedResourceCount == 0)
        #expect(runtime.selectedLanguage == .zhHans)
        #expect(runtime.localizedString("title") == "B-ZH")
    }

    @Test("Bounded resource cache and dynamic formatting")
    func boundedCacheAndFormatting() throws {
        let fixture = try Fixture(prefix: "A")
        defer { fixture.cleanup() }
        let runtime = fixture.runtime(capacity: 1)
        #expect(runtime.localizedFormat("message", arguments: ["hello", 42]) == "hello 42 %")
        #expect(runtime.localizedFormat("message", arguments: ["world", 7]) == "world 7 %")
        #expect(runtime.localizedString("title", tableName: "Other") == "A-EN-Other")
        #expect(runtime.cachedResourceCount == 1)
        #expect(runtime.localizedString("title") == "A-EN")
        #expect(runtime.cachedResourceCount == 1)
    }

    @Test("Concurrent queries and reconfiguration use complete snapshots")
    func concurrentQueries() throws {
        let first = try Fixture(prefix: "A")
        defer { first.cleanup() }
        let second = try Fixture(prefix: "B")
        defer { second.cleanup() }
        second.defaults.set("zhHans", forKey: "language")
        let runtime = first.runtime()
        // Capture only Sendable values; the runtime owns synchronized configuration.
        let firstBundle = first.bundle
        let secondBundle = second.bundle
        let firstSuite = first.suite
        let secondSuite = second.suite
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            if index.isMultiple(of: 10) {
                let useFirst = index.isMultiple(of: 20)
                if let defaults = UserDefaults(suiteName: useFirst ? firstSuite : secondSuite) {
                    runtime.configure(userDefaults: defaults, storageKey: "language",
                                      defaultBundle: useFirst ? firstBundle : secondBundle)
                }
            } else {
                let value = runtime.localizedString("title")
                #expect(value == "A-EN" || value == "B-ZH")
            }
        }
        #expect(runtime.cachedResourceCount <= 1)
    }
}
