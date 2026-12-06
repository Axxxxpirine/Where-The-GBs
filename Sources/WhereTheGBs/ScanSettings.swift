import Foundation

/// Scan options from the interface settings. The interface and the background scan
/// both use this, so their snapshots stay comparable.
enum ScanSettings {
    static func detectedCloudProviders(home: String = NSHomeDirectory()) -> [CloudProvider] {
        let cloudRoot = URL(fileURLWithPath: home).appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: cloudRoot,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: keys).isDirectory) == true else { return nil }
            return CloudProvider(name: url.lastPathComponent, path: url.path)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Never chosen yet: every detected provider is selected, and the choice is saved.
    static func selectedProviderNames(defaults: UserDefaults, detected: [CloudProvider]) -> Set<String> {
        if defaults.object(forKey: "selectedCloudProviders") == nil {
            let names = Set(detected.map(\.name))
            defaults.set(Array(names).sorted(), forKey: "selectedCloudProviders")
            return names
        }
        return Set(defaults.stringArray(forKey: "selectedCloudProviders") ?? [])
    }

    static func options(
        defaults: UserDefaults,
        home: String = NSHomeDirectory(),
        hasFullDiskAccess: Bool
    ) -> DiskScanner.Options {
        let detected = detectedCloudProviders(home: home)
        let selected = selectedProviderNames(defaults: defaults, detected: detected)
        let included = defaults.bool(forKey: "scanCloudStorage")
            ? selected.intersection(Set(detected.map(\.name)))
            : []
        return DiskScanner.Options(includedCloudProviders: included, hasFullDiskAccess: hasFullDiskAccess)
    }
}
