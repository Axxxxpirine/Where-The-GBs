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
    @Published var isScanning = false
    @Published var progress = ScanProgress.idle
    @Published var errorMessage: String?

    private(set) var database: StorageDatabase?
    private var scanner: DiskScanner?
    private var scanTask: Task<Void, Never>?

    init(databaseURL: URL? = nil) {
        do {
            let database = try StorageDatabase(url: databaseURL ?? StorageDatabase.defaultURL())
            self.database = database
            scanner = DiskScanner(database: database)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var selectedScan: ScanRecord? {
        scans.first { $0.id == selectedScanID }
    }

    var comparisonScan: ScanRecord? {
        scans.first { $0.id == comparisonScanID }
    }

    var fullDiskAccessLikelyGranted: Bool {
        let protectedPath = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC"
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: protectedPath)
            return true
        } catch {
            return false
        }
    }

    func start() async {
        await refreshScans()
    }

    func startScan() {
        guard !isScanning, let scanner else { return }
        isScanning = true
        progress = .idle
        errorMessage = nil
        scanTask = Task { [self] in
            do {
                let newScanID = try await scanner.scan { [weak self] progress in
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
        guard let database, let selectedScanID else {
            rootEntries = []
            changes = []
            return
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
            rootEntries = try await roots
            changes = try await newChanges
            selectedEntry = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadChildren(of entry: StorageEntry) async throws -> [StorageEntry] {
        guard let database else { return [] }
        let comparisonScanID = self.comparisonScanID
        return try await Task.detached {
            try database.children(scanID: entry.scanID, parentPath: entry.path, comparedWith: comparisonScanID)
        }.value
    }

    func deleteSelectedScan() async {
        guard let database, let selectedScanID, !isScanning else { return }
        do {
            try await Task.detached { try database.deleteScan(id: selectedScanID) }.value
            self.selectedScanID = nil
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

    private func chooseDefaultComparison() {
        guard let selectedScanID,
              let selectedIndex = scans.firstIndex(where: { $0.id == selectedScanID }) else {
            comparisonScanID = nil
            return
        }
        if let comparisonScanID,
           comparisonScanID != selectedScanID,
           scans.contains(where: { $0.id == comparisonScanID }) {
            return
        }
        comparisonScanID = scans.dropFirst(selectedIndex + 1).first(where: { $0.status == .completed })?.id
    }
}
