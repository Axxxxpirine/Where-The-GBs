// Synthetic UI evidence only. This helper never orders a window on screen or
// activates the app, and uses an isolated temporary database and preferences.
import AppKit
import SwiftUI

@main
struct RenderUIPreviews {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("WhereTheGBs-UI-\(UUID())")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let suite = "WhereTheGBs-UI-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(databaseURL: temporary.appendingPathComponent("preview.sqlite"), defaults: defaults)
        let database = model.database!
        let gb: Int64 = 1_000_000_000
        let now = Date(timeIntervalSince1970: 1_790_064_000)
        let root = "/System/Volumes/Data"
        let names = ["Users", "Applications", "Library", "private", "opt", "usr", "System", "Volumes"]
        let sizes: [Int64] = [492, 98, 66, 36, 12, 5, 1, 0]
        for index in 0..<3 {
            let id = UUID()
            let date = now.addingTimeInterval(Double(-index * 86400))
            let scan = ScanRecord(id: id, startedAt: date, finishedAt: date, rootPath: root, volumeName: "Macintosh HD", totalCapacity: 1_000 * gb, freeSpace: (index == 0 ? 268 : 280) * gb, status: .completed, itemCount: 284_512, errorCount: 8, excludedCloudCount: 2, includedCloudProviders: [], hadFullDiskAccess: true)
            let writer = try database.createWriter()
            try writer.begin(scan)
            func entry(_ path: String, parent: String?, name: String, size: Int64, kind: StorageEntry.Kind = .directory) -> StorageEntry {
                StorageEntry(scanID: id, path: path, parentPath: parent, name: name, kind: kind, logicalSize: size, allocatedSize: size, modificationDate: date, isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil)
            }
            try writer.insert(entry(root, parent: nil, name: "Data", size: (index == 0 ? 710 : 698) * gb))
            for (offset, name) in names.enumerated() {
                let size = sizes[offset] - (index > 0 && offset == 0 ? 12 : 0)
                try writer.insert(entry(root + "/" + name, parent: root, name: name, size: size * gb))
            }
            try writer.insert(entry(root + "/Library/Caches", parent: root + "/Library", name: "Caches", size: (index == 0 ? 21 : 8) * gb))
            try writer.insert(entry(root + "/Library/Application Support", parent: root + "/Library", name: "Application Support", size: 44 * gb))
            if index > 0 {
                try writer.insert(entry(root + "/Users/demo/Downloads/archive.zip", parent: root + "/Users", name: "archive.zip", size: 3 * gb, kind: .file))
            } else {
                try writer.insert(entry(root + "/Users/demo/Movies/Export-final.mov", parent: root + "/Users", name: "Export-final.mov", size: 2 * gb, kind: .file))
            }
            try writer.insert(entry(root + "/Users/demo/Library/CloudStorage/Drive", parent: root + "/Users", name: "Drive — cloud exclu", size: -1, kind: .excludedCloud))
            try writer.finish(scanID: id, status: .completed, itemCount: 284_512, errorCount: 8, excludedCloudCount: 2)
        }

        var displayModel = model
        func settle(_ seconds: TimeInterval = 0.5) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        func render(_ name: String, section: AppSection, width: CGFloat, height: CGFloat, dark: Bool, selected: Bool = true) throws {
            let view = ContentView(initialSection: section)
                .environmentObject(displayModel)
                .environment(\.locale, Locale(identifier: "fr_CH"))
                .environment(\.colorScheme, dark ? .dark : .light)
            let hosting = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
            settle()
            if selected, let scan = displayModel.selectedScan {
                let children = try database.children(scanID: scan.id, parentPath: root, comparedWith: model.comparisonScanID)
                displayModel.selectedEntry = children.first { $0.name == "Library" }
            }
            settle()
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { fatalError("Cannot create bitmap") }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode bitmap") }
            try data.write(to: output.appendingPathComponent(name + ".png"))
            window.contentView = nil
            window.close()
            print("Rendered \(name): \(Int(width)) × \(Int(height)), synthetic data, window never shown")
        }
        try render("occupied-light", section: .occupiedSpace, width: 1120, height: 760, dark: false)
        try render("occupied-dark", section: .occupiedSpace, width: 1120, height: 760, dark: true)
        try render("occupied-compact", section: .occupiedSpace, width: 980, height: 680, dark: false)
        try render("evolution-light", section: .evolution, width: 1120, height: 760, dark: false)
        try render("evolution-dark", section: .evolution, width: 980, height: 680, dark: true)
        try render("history-light", section: .history, width: 980, height: 680, dark: false)
        displayModel = AppModel(databaseURL: temporary.appendingPathComponent("empty.sqlite"), defaults: defaults)
        try render("empty-access", section: .occupiedSpace, width: 980, height: 680, dark: false, selected: false)
        displayModel.isScanning = true
        displayModel.scanStartedAt = Date().addingTimeInterval(-34)
        displayModel.progress = ScanProgress(currentPath: "/Users/demo/Library/Application Support/Un dossier au nom particulièrement long/Cache", itemCount: 124_381, bytesSeen: 43 * gb, errorCount: 2)
        try render("scanning-empty", section: .occupiedSpace, width: 980, height: 680, dark: true, selected: false)
    }
}
