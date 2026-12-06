import Foundation

/// The rows of one folder, shared by the interface and the MCP server.
enum FolderListing {
    /// Adds the unrecorded remainder of a folder as one row, and the items that
    /// left the folder since the reference scan after the current ones.
    static func rows(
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

    /// Accepts what an agent naturally types: `~/Library`, `/Users/alex/` or the full
    /// path on the scanned volume (`/System/Volumes/Data/Users/alex`).
    static func normalize(_ input: String, rootPath: String, home: String = NSHomeDirectory()) -> String {
        var path = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" {
            path = home
        } else if path.hasPrefix("~/") {
            path = home + path.dropFirst(1)
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path.isEmpty || path == "/" {
            return rootPath
        }
        if rootPath == "/" || path == rootPath || path.hasPrefix(rootPath + "/") {
            return path
        }
        return path.hasPrefix("/") ? rootPath + path : rootPath + "/" + path
    }
}
