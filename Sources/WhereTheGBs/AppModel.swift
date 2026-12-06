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
    /// A scan run by another process (usually started by an AI agent through MCP).
    @Published private(set) var backgroundStatus: ScanStatus?
    @Published var scanStartedAt: Date?
    @Published var progress = ScanProgress.idle
    @Published var errorMessage: String?
    @Published var includeCloudStorage = false
    @Published var cloudProviders: [CloudProvider] = []
    @Published var selectedCloudProviderNames: Set<String> = []

    private(set) var database: StorageDatabase?
    private var backgroundTimer: Timer?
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
        watchBackgroundScans()
    }

    var isScanBusy: Bool { isScanning || backgroundStatus != nil }

    private var historyDirectory: URL? { database?.url.deletingLastPathComponent() }

    /// Polls the shared scan lock once a second. When a scan from another process
    /// ends, the history is reloaded to show its snapshot.
    private func watchBackgroundScans() {
        guard backgroundTimer == nil else { return }
        checkBackgroundScan()
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkBackgroundScan() }
        }
    }

    func checkBackgroundScan() {
        guard !isScanning, let historyDirectory else { return }
        let observation = ScanObservation.current(in: historyDirectory)
        if observation.isRunning {
            let status = observation.status?.state == .running ? observation.status : nil
            if backgroundStatus == nil || status != nil {
                backgroundStatus = status ?? ScanStatus(
                    jobID: UUID(), origin: .agent, state: .running, startedAt: Date(), updatedAt: Date(),
                    finishedAt: nil, itemCount: 0, bytesSeen: 0, errorCount: 0, scanID: nil, failure: nil
                )
            }
        } else if backgroundStatus != nil {
            backgroundStatus = nil
            Task { await refreshScans(selecting: observation.status?.scanID) }
        }
    }

    func cancelBackgroundScan() {
        guard let backgroundStatus, let historyDirectory else { return }
        do {
            try ScanCancelRequest(directory: historyDirectory).request(jobID: backgroundStatus.jobID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startScan() {
        refreshFullDiskAccess()
        guard hasFullDiskAccess else {
            openFullDiskAccessSettings()
            return
        }
        guard !isScanBusy, !isExporting, let database else { return }
        isScanning = true
        scanStartedAt = Date()
        progress = .idle
        errorMessage = nil
        refreshCloudProviders()
        let options = ScanSettings.options(defaults: defaults, hasFullDiskAccess: hasFullDiskAccess)
        let pendingMaintenance = maintenanceTask
        scanTask = Task { [self] in
            // A compaction holds the database: let it end before the scan writes.
            await pendingMaintenance?.value
            do {
                let job = ScanJob(database: database, jobID: UUID(), origin: .app)
                let newScanID = try await job.run(options: options) { [weak self] progress in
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

    nonisolated static func children(
        of entry: StorageEntry,
        current: [StorageEntry],
        removed: [StorageEntry]
    ) -> [StorageEntry] {
        FolderListing.rows(of: entry, current: current, removed: removed)
    }

    func deleteSelectedScan() async {
        guard let selectedScanID else { return }
        await deleteScan(id: selectedScanID)
    }

    func deleteScan(id: UUID) async {
        guard let database, !isScanBusy, !isExporting else { return }
        do {
            try await Task.detached { try database.deleteScan(id: id) }.value
            if selectedScanID == id { selectedScanID = nil }
            await refreshScans()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var canExport: Bool {
        database != nil && selectedScan != nil && !isExporting && !isScanBusy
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
        cloudProviders = ScanSettings.detectedCloudProviders()
        selectedCloudProviderNames = ScanSettings.selectedProviderNames(defaults: defaults, detected: cloudProviders)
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
