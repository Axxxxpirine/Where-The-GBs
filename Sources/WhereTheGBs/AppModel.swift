import AppKit
import Combine
import Foundation

@MainActor
final class AppModel: ObservableObject {
    @Published var scans: [ScanRecord] = []
    @Published var selectedScanID: UUID?
    @Published var comparisonScanID: UUID?
    @Published var rootEntries: [StorageEntry] = []
    @Published var changes: [StorageChange] = []
    @Published var selectedEntry: StorageEntry?
    @Published private(set) var isLoadingSelection = false
    @Published var isScanning = false
    @Published var scanStartedAt: Date?
    @Published var progress = ScanProgress.idle
    @Published var errorMessage: String?
    @Published var includeCloudStorage = false
    @Published var cloudProviders: [CloudProvider] = []
    @Published var selectedCloudProviderNames: Set<String> = []

    private(set) var database: StorageDatabase?
    private var scanner: DiskScanner?
    private var scanTask: Task<Void, Never>?
    private var selectionRevision = 0
    private let defaults: UserDefaults

    init(databaseURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        includeCloudStorage = defaults.bool(forKey: "scanCloudStorage")
        do {
            let database = try StorageDatabase(url: databaseURL ?? StorageDatabase.defaultURL())
            self.database = database
            scanner = DiskScanner(database: database)
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshCloudProviders()
    }

    var selectedScan: ScanRecord? {
        scans.first { $0.id == selectedScanID }
    }

    var comparisonScan: ScanRecord? {
        scans.first { $0.id == comparisonScanID }
    }

    var compatibleComparisonScans: [ScanRecord] {
        guard let selectedScan else { return [] }
        return scans.filter {
            $0.status == .completed
                && $0.id != selectedScan.id
                && $0.includedCloudProviders == selectedScan.includedCloudProviders
                && $0.hadFullDiskAccess == selectedScan.hadFullDiskAccess
        }
    }

    var fullDiskAccessLikelyGranted: Bool {
        let home = NSHomeDirectory()
        let protectedPaths = [
            home + "/Library/Messages",
            home + "/Library/Mail",
            home + "/Library/Safari"
        ]
        for path in protectedPaths where FileManager.default.fileExists(atPath: path) {
            if (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil {
                return true
            }
        }
        return false
    }

    func start() async {
        refreshCloudProviders()
        await refreshScans()
    }

    func startScan() {
        guard fullDiskAccessLikelyGranted else {
            openFullDiskAccessSettings()
            return
        }
        guard !isScanning, let scanner else { return }
        isScanning = true
        scanStartedAt = Date()
        progress = .idle
        errorMessage = nil
        let includedCloudProviders = includeCloudStorage ? selectedCloudProviderNames : []
        let options = DiskScanner.Options(
            includedCloudProviders: includedCloudProviders,
            hasFullDiskAccess: fullDiskAccessLikelyGranted
        )
        scanTask = Task { [self] in
            do {
                let newScanID = try await scanner.scan(options: options) { [weak self] progress in
                    Task { @MainActor in
                        self?.progress = progress
                    }
                }
                await refreshScans(selecting: newScanID)
            } catch is CancellationError {
                await refreshScans()
            } catch {
                errorMessage = error.localizedDescription
                await refreshScans()
            }
            isScanning = false
            scanStartedAt = nil
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    func refreshScans(selecting scanID: UUID? = nil) async {
        guard let database else { return }
        do {
            scans = try await Task.detached { try database.scans() }.value
            if let scanID {
                selectedScanID = scanID
            } else if selectedScanID == nil || !scans.contains(where: { $0.id == selectedScanID }) {
                selectedScanID = scans.first(where: { $0.status == .completed })?.id
            }
            chooseDefaultComparison()
            await reloadSelection()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadSelection() async {
        selectionRevision += 1
        let revision = selectionRevision
        if let comparisonScanID,
           !compatibleComparisonScans.contains(where: { $0.id == comparisonScanID }) {
            chooseDefaultComparison()
        }
        selectedEntry = nil
        guard let database, let selectedScanID else {
            rootEntries = []
            changes = []
            isLoadingSelection = false
            return
        }
        isLoadingSelection = true
        defer {
            if revision == selectionRevision { isLoadingSelection = false }
        }
        do {
            let comparisonScanID = self.comparisonScanID
            async let roots = Task.detached {
                try database.children(scanID: selectedScanID, parentPath: nil, comparedWith: comparisonScanID)
            }.value
            async let newChanges = Task.detached { () -> [StorageChange] in
                guard let comparisonScanID else { return [] }
                return try database.largestChanges(currentScanID: selectedScanID, previousScanID: comparisonScanID)
            }.value
            let loadedRoots = try await roots
            let loadedChanges = try await newChanges
            guard revision == selectionRevision,
                  self.selectedScanID == selectedScanID,
                  self.comparisonScanID == comparisonScanID else { return }
            rootEntries = loadedRoots
            changes = loadedChanges
        } catch {
            if revision == selectionRevision {
                rootEntries = []
                changes = []
                errorMessage = error.localizedDescription
            }
        }
    }

    func loadChildren(of entry: StorageEntry) async throws -> [StorageEntry] {
        guard let database else { return [] }
        let comparisonScanID = self.comparisonScanID
        var entries = try await Task.detached {
            try database.children(scanID: entry.scanID, parentPath: entry.path, comparedWith: comparisonScanID)
        }.value
        guard entry.isDirectory else { return entries }

        let representedLogical = entries.reduce(Int64(0)) { $0 + $1.logicalSize }
        let representedAllocated = entries.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let groupedLogical = max(0, entry.logicalSize - representedLogical)
        let groupedAllocated = max(0, entry.allocatedSize - representedAllocated)
        guard groupedLogical > 0 || groupedAllocated > 0 else { return entries }

        let previousRepresented = entries.reduce(Int64(0)) { partial, child in
            partial + (child.previousAllocatedSize ?? 0)
        }
        let previousGrouped = entry.previousAllocatedSize.map { max(0, $0 - previousRepresented) }
        entries.append(
            StorageEntry(
                scanID: entry.scanID,
                path: entry.path + "/.wherethegbs-grouped-small-files",
                parentPath: entry.path,
                name: "Petits éléments regroupés",
                kind: .aggregate,
                logicalSize: groupedLogical,
                allocatedSize: groupedAllocated,
                modificationDate: nil,
                isPackage: false,
                isHidden: false,
                readError: nil,
                previousAllocatedSize: previousGrouped
            )
        )
        return entries.sorted {
            if $0.allocatedSize == $1.allocatedSize { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.allocatedSize > $1.allocatedSize
        }
    }

    func deleteSelectedScan() async {
        guard let selectedScanID else { return }
        await deleteScan(id: selectedScanID)
    }

    func deleteScan(id: UUID) async {
        guard let database, !isScanning else { return }
        do {
            try await Task.detached { try database.deleteScan(id: id) }.value
            if selectedScanID == id { selectedScanID = nil }
            await refreshScans()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openFullDiskAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else { return }
        NSWorkspace.shared.open(url)
    }

    func setCloudStorageEnabled(_ enabled: Bool) {
        includeCloudStorage = enabled
        defaults.set(enabled, forKey: "scanCloudStorage")
    }

    func setCloudProvider(_ name: String, included: Bool) {
        if included {
            selectedCloudProviderNames.insert(name)
        } else {
            selectedCloudProviderNames.remove(name)
        }
        defaults.set(Array(selectedCloudProviderNames).sorted(), forKey: "selectedCloudProviders")
    }

    func isCloudProviderSelected(_ name: String) -> Bool {
        selectedCloudProviderNames.contains(name)
    }

    var cloudSelectionSummary: String {
        guard includeCloudStorage else { return "Clouds exclus" }
        let count = selectedCloudProviderNames.intersection(Set(cloudProviders.map(\.name))).count
        return count == 0 ? "Aucun cloud" : "Clouds : \(count)/\(cloudProviders.count)"
    }

    private func refreshCloudProviders() {
        let cloudRoot = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/CloudStorage", isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: cloudRoot,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []
        cloudProviders = urls.compactMap { url in
            guard (try? url.resourceValues(forKeys: keys).isDirectory) == true else { return nil }
            return CloudProvider(name: url.lastPathComponent, path: url.path)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if defaults.object(forKey: "selectedCloudProviders") == nil {
            selectedCloudProviderNames = Set(cloudProviders.map(\.name))
            defaults.set(Array(selectedCloudProviderNames).sorted(), forKey: "selectedCloudProviders")
        } else {
            selectedCloudProviderNames = Set(defaults.stringArray(forKey: "selectedCloudProviders") ?? [])
        }
    }

    private func chooseDefaultComparison() {
        guard let selectedScanID,
              let selectedIndex = scans.firstIndex(where: { $0.id == selectedScanID }) else {
            comparisonScanID = nil
            return
        }
        if let comparisonScanID,
           comparisonScanID != selectedScanID,
           compatibleComparisonScans.contains(where: { $0.id == comparisonScanID }) {
            return
        }
        let currentScope = scans[selectedIndex].includedCloudProviders
        comparisonScanID = scans.dropFirst(selectedIndex + 1).first(where: {
            $0.status == .completed
                && $0.includedCloudProviders == currentScope
                && $0.hadFullDiskAccess == scans[selectedIndex].hadFullDiskAccess
        })?.id
    }
}
