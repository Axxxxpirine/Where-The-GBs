import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    @Published var scans: [ScanRecord] = []
    @Published var selectedScanID: UUID? {
        didSet { if oldValue != selectedScanID { selectionDidChange() } }
    }
    @Published var comparisonScanID: UUID? {
        didSet { if oldValue != comparisonScanID { selectionDidChange() } }
    }
    @Published var rootEntries: [StorageEntry] = []
    @Published var changes: [StorageChange] = []
    @Published var selectedEntry: StorageEntry?
    @Published private(set) var isLoadingSelection = false
    @Published private(set) var hasLoadedHistory = false
    @Published private(set) var hasFullDiskAccess: Bool
    @Published private(set) var isExporting = false
    @Published var exportMessage: String?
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
    private var reloadTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?
    private var selectionRevision = 0
    private var isUpdatingSelection = false
    private var activationObserver: AnyCancellable?
    private let defaults: UserDefaults

    init(databaseURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasFullDiskAccess = Self.probeFullDiskAccess()
        includeCloudStorage = defaults.bool(forKey: "scanCloudStorage")
        do {
            let database = try StorageDatabase(url: databaseURL ?? StorageDatabase.defaultURL())
            self.database = database
            scanner = DiskScanner(database: database)
        } catch {
            errorMessage = error.localizedDescription
        }
        refreshCloudProviders()
        // Returning from System Settings is the moment access usually changes.
        activationObserver = NotificationCenter.default
            .publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFullDiskAccess() }
            }
    }

    var selectedScan: ScanRecord? {
        scans.first { $0.id == selectedScanID }
    }

    var comparisonScan: ScanRecord? {
        scans.first { $0.id == comparisonScanID }
    }

    var completedScans: [ScanRecord] {
        scans.filter { $0.status == .completed }
    }

    /// Earlier scans measured the same way: same root, engine, clouds and access.
    /// A later scan is never a reference, so variations always read forward in time.
    var compatibleComparisonScans: [ScanRecord] {
        guard let selectedScan else { return [] }
        return scans.filter {
            $0.startedAt < selectedScan.startedAt && selectedScan.isComparable(with: $0)
        }
    }

    /// Full disk access cannot be queried directly. Listing a folder that macOS only
    /// shows to apps with that access is a reliable sign. When none of these folders
    /// exists, the answer is unknown: scanning stays possible and the scan still
    /// reports the zones it could not read.
    nonisolated static func probeFullDiskAccess(home: String = NSHomeDirectory()) -> Bool {
        let protectedLocations = [
            "Library/Messages",
            "Library/Mail",
            "Library/Safari",
            "Library/Cookies",
            "Library/HomeKit",
            "Library/Suggestions",
            "Library/Containers/com.apple.Safari",
            "Library/Application Support/AddressBook"
        ]
        var foundProtectedLocation = false
        for location in protectedLocations {
            let path = home + "/" + location
            guard FileManager.default.fileExists(atPath: path) else { continue }
            foundProtectedLocation = true
            if (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil {
                return true
            }
        }
        return !foundProtectedLocation
    }

    func refreshFullDiskAccess() {
        let granted = Self.probeFullDiskAccess()
        if granted != hasFullDiskAccess { hasFullDiskAccess = granted }
    }

    func start() async {
        refreshFullDiskAccess()
        refreshCloudProviders()
        await refreshScans()
        runMaintenance()
    }

    func startScan() {
        refreshFullDiskAccess()
        guard hasFullDiskAccess else {
            openFullDiskAccessSettings()
            return
        }
        guard !isScanning, !isExporting, let scanner else { return }
        isScanning = true
        scanStartedAt = Date()
        progress = .idle
        errorMessage = nil
        refreshCloudProviders()
        let detectedProviders = Set(cloudProviders.map(\.name))
        let includedCloudProviders = includeCloudStorage
            ? selectedCloudProviderNames.intersection(detectedProviders)
            : []
        let options = DiskScanner.Options(
            includedCloudProviders: includedCloudProviders,
            hasFullDiskAccess: hasFullDiskAccess
        )
        let pendingMaintenance = maintenanceTask
        scanTask = Task { [self] in
            // A compaction holds the database: let it end before the scan writes.
            await pendingMaintenance?.value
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
            scanTask = nil
            runMaintenance()
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    func refreshScans(selecting scanID: UUID? = nil) async {
        guard let database else {
            hasLoadedHistory = true
            return
        }
        do {
            let loadedScans = try await Task.detached { try database.scans() }.value
            // Apply scans, selection and comparison together, then load once.
            isUpdatingSelection = true
            scans = loadedScans
            if let scanID {
                selectedScanID = scanID
            } else if selectedScanID == nil || !scans.contains(where: { $0.id == selectedScanID }) {
                selectedScanID = completedScans.first?.id
            }
            ensureValidComparison()
            isUpdatingSelection = false
            hasLoadedHistory = true
            await reloadSelection()
        } catch {
            isUpdatingSelection = false
            hasLoadedHistory = true
            errorMessage = error.localizedDescription
        }
    }

    /// Reloads the selected scan and its comparison. Concurrent requests collapse
    /// into the latest one.
    func reloadSelection() async {
        scheduleReload()
        await reloadTask?.value
    }

    private func selectionDidChange() {
        guard !isUpdatingSelection else { return }
        isUpdatingSelection = true
        ensureValidComparison()
        isUpdatingSelection = false
        scheduleReload()
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        selectedEntry = nil
        isLoadingSelection = selectedScanID != nil
        reloadTask = Task { [weak self] in
            await self?.loadSelection()
        }
    }

    private func loadSelection() async {
        selectionRevision += 1
        let revision = selectionRevision
        guard let database, let selectedScanID else {
            rootEntries = []
            changes = []
            isLoadingSelection = false
            return
        }
        let comparisonScanID = self.comparisonScanID
        do {
            async let roots = Task.detached {
                try database.children(scanID: selectedScanID, parentPath: nil, comparedWith: comparisonScanID)
            }.value
            async let newChanges = Task.detached { () -> [StorageChange] in
                guard let comparisonScanID else { return [] }
                return try database.largestChanges(currentScanID: selectedScanID, previousScanID: comparisonScanID)
            }.value
            let loadedRoots = try await roots
            let loadedChanges = try await newChanges
            guard revision == selectionRevision, !Task.isCancelled else { return }
            rootEntries = loadedRoots
            changes = loadedChanges
        } catch {
            guard revision == selectionRevision, !Task.isCancelled else { return }
            rootEntries = []
            changes = []
            errorMessage = error.localizedDescription
        }
        isLoadingSelection = false
    }

    func loadChildren(of entry: StorageEntry) async throws -> [StorageEntry] {
        guard let database, entry.canExpand else { return [] }
        let comparisonScanID = self.comparisonScanID
        let (current, removed) = try await Task.detached { () -> ([StorageEntry], [StorageEntry]) in
            let current = try database.children(scanID: entry.scanID, parentPath: entry.path, comparedWith: comparisonScanID)
            let removed = try comparisonScanID.map {
                try database.removedChildren(scanID: entry.scanID, parentPath: entry.path, previousScanID: $0)
            } ?? []
            return (current, removed)
        }.value
        return Self.children(of: entry, current: current, removed: removed)
    }

    /// Adds the unrecorded remainder of a folder as one row, and the items that
    /// left the folder since the reference scan after the current ones.
    nonisolated static func children(
        of entry: StorageEntry,
        current: [StorageEntry],
        removed: [StorageEntry]
    ) -> [StorageEntry] {
        var entries = current
        let representedLogical = current.reduce(Int64(0)) { $0 + $1.logicalSize }
        let representedAllocated = current.reduce(Int64(0)) { $0 + $1.allocatedSize }
        let groupedLogical = max(0, entry.logicalSize - representedLogical)
        let groupedAllocated = max(0, entry.allocatedSize - representedAllocated)

        if groupedLogical > 0 || groupedAllocated > 0 {
            // The remainder's previous size is known only if every row was recorded in
            // both scans. An item crossing the recording threshold moves its size
            // between the remainder and its own row, which would fake a variation.
            let everyRowMatched = removed.isEmpty && current.allSatisfy { $0.previousAllocatedSize != nil }
            let previousRepresented = current.reduce(Int64(0)) { $0 + ($1.previousAllocatedSize ?? 0) }
            let previousGrouped = everyRowMatched
                ? entry.previousAllocatedSize.map { max(0, $0 - previousRepresented) }
                : nil
            entries.append(
                StorageEntry(
                    scanID: entry.scanID,
                    path: entry.path + "/.wherethegbs-grouped-small-files",
                    parentPath: entry.path,
                    name: PrivacyRules.isPrivateRoot(entry.path) ? String(localized: "Personal content, not itemized") : String(localized: "Grouped small items"),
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
        }
        entries.sort {
            if $0.allocatedSize == $1.allocatedSize { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.allocatedSize > $1.allocatedSize
        }
        return entries + removed
    }

    func deleteSelectedScan() async {
        guard let selectedScanID else { return }
        await deleteScan(id: selectedScanID)
    }

    func deleteScan(id: UUID) async {
        guard let database, !isScanning, !isExporting else { return }
        do {
            try await Task.detached { try database.deleteScan(id: id) }.value
            if selectedScanID == id { selectedScanID = nil }
            await refreshScans()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var canExport: Bool {
        database != nil && selectedScan != nil && !isExporting && !isScanning
    }

    func exportScans(allHistory: Bool = false) {
        guard canExport, let database, let selectedScan else { return }
        let reference = comparisonScan
        let records = allHistory ? completedScans : [selectedScan] + (reference.map { [$0] } ?? [])
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = allHistory ? "WhereTheGBs-history.json" : "WhereTheGBs-\(selectedScan.startedAt.formatted(.iso8601.year().month().day().dateSeparator(.dash))).json"
        panel.title = String(localized: "Export as JSON")
        panel.message = String(localized: "\(records.count) snapshot(s), with the recorded paths and sizes, without file contents.")
        panel.prompt = String(localized: "Export")
        isExporting = true
        panel.begin { [weak self] response in
            guard let self else { return }
            guard response == .OK, let destination = panel.url else {
                self.isExporting = false
                return
            }
            Task { @MainActor in
                defer { self.isExporting = false }
                do {
                    try await Task.detached(priority: .utility) {
                        try database.exportJSON(to: destination, scanIDs: records.map(\.id), selectedScanID: selectedScan.id, referenceScanID: reference?.id)
                    }.value
                    self.exportMessage = String(localized: "\(records.count) snapshot(s) saved to \(destination.lastPathComponent). You can open the file in another tool or attach it to an analysis.")
                } catch {
                    self.errorMessage = String(localized: "Export failed: \(error.localizedDescription)")
                }
            }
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
        guard includeCloudStorage else { return String(localized: "Clouds excluded") }
        let count = selectedCloudProviderNames.intersection(Set(cloudProviders.map(\.name))).count
        return count == 0 ? String(localized: "No clouds") : String(localized: "Clouds: \(count)/\(cloudProviders.count)")
    }

    /// Compacts the history and empties its write-ahead log in the background.
    private func runMaintenance() {
        guard let database, maintenanceTask == nil else { return }
        maintenanceTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Result { try database.performMaintenance() }
            }.value
            guard let self else { return }
            if case .failure(let error) = result {
                errorMessage = error.localizedDescription
            }
            maintenanceTask = nil
        }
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

    /// Keeps a valid reference, or picks the most recent compatible earlier scan.
    private func ensureValidComparison() {
        let candidates = compatibleComparisonScans
        if let comparisonScanID, candidates.contains(where: { $0.id == comparisonScanID }) {
            return
        }
        comparisonScanID = candidates.first?.id
    }
}
