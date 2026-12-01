import Foundation

/// Synchronous runtime for packaged localization resources. The lock protects
/// configuration and cache state; resource resolution/parsing happens outside it.
final class SHCLocalizationRuntime: @unchecked Sendable {
    private struct Configuration {
        let defaults: UserDefaults
        let storageKey: String
        let bundle: Bundle
        let generation: UInt64
    }

    private struct Context {
        let bundle: Bundle
        let language: SHCAppLanguagePreference
        let generation: UInt64
    }

    private struct ResourceKey: Hashable {
        let bundleURL: URL
        let resourceName: String
        let tableName: String?
    }

    private enum Resource {
        case bundle(Bundle)
        case dictionary([String: String])

        func string(for key: String, tableName: String?) -> String {
            switch self {
            case .bundle(let bundle):
                SHCLocalizationDiagnostics.count("branch.localizedBundle")
                return SHCLocalizationDiagnostics.measure("lookup.localizedBundle") {
                    bundle.localizedString(forKey: key, value: nil, table: tableName)
                }
            case .dictionary(let dictionary):
                SHCLocalizationDiagnostics.count("branch.stringsDictionary")
                return SHCLocalizationDiagnostics.measure("lookup.stringsDictionary") {
                    dictionary[key] ?? key
                }
            }
        }
    }

    private let lock = NSLock()
    private var configuration: Configuration
    private var resources: [ResourceKey: Resource] = [:]
    private var insertionOrder: [ResourceKey] = []
    private let capacity: Int

    init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = SHCLocalization.defaultStorageKey,
        defaultBundle: Bundle = .main,
        capacity: Int = 64
    ) {
        self.configuration = Configuration(defaults: userDefaults, storageKey: storageKey, bundle: defaultBundle, generation: 0)
        self.capacity = max(1, capacity)
    }

    func configure(userDefaults: UserDefaults, storageKey: String, defaultBundle: Bundle) {
        lock.lock()
        defer { lock.unlock() }
        configuration = Configuration(
            defaults: userDefaults, storageKey: storageKey, bundle: defaultBundle,
            generation: configuration.generation &+ 1
        )
        resources.removeAll()
        insertionOrder.removeAll()
    }

    private func configurationSnapshot() -> Configuration {
        lock.lock()
        defer { lock.unlock() }
        return configuration
    }

    private func language(for config: Configuration) -> SHCAppLanguagePreference {
        SHCLocalizationDiagnostics.measure("language.defaults") {
            guard let rawValue = config.defaults.string(forKey: config.storageKey),
                  let language = SHCAppLanguagePreference(rawValue: rawValue) else { return .system }
            return language
        }
    }

    var selectedLanguage: SHCAppLanguagePreference {
        get { language(for: configurationSnapshot()) }
        set {
            // Snapshot before calling Foundation: UserDefaults may notify observers
            // synchronously. An overlapping configure is allowed to replace this
            // configuration; never hold our lock across notification delivery.
            let config = configurationSnapshot()
            config.defaults.set(newValue.rawValue, forKey: config.storageKey)
        }
    }

    private func context(bundle: Bundle?) -> Context {
        let config = configurationSnapshot()
        return Context(bundle: bundle ?? config.bundle, language: language(for: config), generation: config.generation)
    }

    private func cachedResource(for key: ResourceKey, generation: UInt64) -> Resource? {
        lock.lock()
        defer { lock.unlock() }
        guard configuration.generation == generation else { return nil }
        return resources[key]
    }

    private func store(_ resource: Resource, for key: ResourceKey, generation: UInt64) -> Resource {
        lock.lock()
        defer { lock.unlock() }
        guard configuration.generation == generation else { return resource }
        if let existing = resources[key] { return existing }
        if resources.count >= capacity, let oldest = insertionOrder.first {
            resources.removeValue(forKey: oldest)
            insertionOrder.removeFirst()
        }
        resources[key] = resource
        insertionOrder.append(key)
        return resource
    }

    private func resolve(bundle: Bundle, resourceName: String, tableName: String?) -> Resource? {
        if let path = SHCLocalizationDiagnostics.measure("resource.lprojPath", {
            bundle.path(forResource: resourceName, ofType: "lproj")
        }), let localizedBundle = SHCLocalizationDiagnostics.measure("resource.bundleInit", {
            Bundle(path: path)
        }) {
            return .bundle(localizedBundle)
        }

        if let stringsPath = SHCLocalizationDiagnostics.measure("resource.stringsPath", {
            bundle.path(forResource: tableName ?? "Localizable", ofType: "strings", inDirectory: "\(resourceName).lproj")
        }), let dictionary = SHCLocalizationDiagnostics.measure("resource.stringsParse", {
            NSDictionary(contentsOfFile: stringsPath) as? [String: String]
        }) {
            return .dictionary(dictionary)
        }
        return nil
    }

    private func lookup(_ key: String, tableName: String?, context: Context) -> String {
        SHCLocalizationDiagnostics.measure("lookup.total") {
            if let resourceName = SHCLocalizationDiagnostics.measure("language.resourceName", { context.language.resourceName }) {
                let resourceKey = ResourceKey(bundleURL: context.bundle.bundleURL.standardizedFileURL,
                                              resourceName: resourceName, tableName: tableName)
                if let cached = cachedResource(for: resourceKey, generation: context.generation) {
                    SHCLocalizationDiagnostics.count("cache.hit")
                    return cached.string(for: key, tableName: tableName)
                }
                SHCLocalizationDiagnostics.count("cache.miss")
                if let resource = resolve(bundle: context.bundle, resourceName: resourceName, tableName: tableName) {
                    let stored = store(resource, for: resourceKey, generation: context.generation)
                    return stored.string(for: key, tableName: tableName)
                }
            }
            // Never cache unresolved resources. Preserve Foundation's final fallback.
            SHCLocalizationDiagnostics.count("cache.bypass")
            SHCLocalizationDiagnostics.count("branch.standardBundle")
            return SHCLocalizationDiagnostics.measure("lookup.standardBundle") {
                context.bundle.localizedString(forKey: key, value: nil, table: tableName)
            }
        }
    }

    func localizedString(_ key: String, tableName: String? = nil, bundle: Bundle? = nil) -> String {
        lookup(key, tableName: tableName, context: context(bundle: bundle))
    }

    func localizedFormat(_ key: String, tableName: String? = nil, bundle: Bundle? = nil, arguments: [CVarArg]) -> String {
        SHCLocalizationDiagnostics.measure("format.total") {
            SHCLocalizationDiagnostics.count(arguments.isEmpty ? "format.noArguments" : "format.withArguments")
            let context = context(bundle: bundle)
            let format = lookup(key, tableName: tableName, context: context)
            let locale = SHCLocalizationDiagnostics.measure("language.formatLocale") { context.language.locale }
            return SHCLocalizationDiagnostics.measure("format.stringFormat") {
                String(format: format, locale: locale, arguments: arguments)
            }
        }
    }

    // Internal observability for deterministic tests; no user text is exported.
    var cachedResourceCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return resources.count
    }
}
