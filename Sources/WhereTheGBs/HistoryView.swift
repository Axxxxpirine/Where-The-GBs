import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var scanToDelete: ScanRecord?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Your snapshots").font(.title3.weight(.semibold))
                    Text("Select a snapshot to see the disk as it was on that date.")
                        .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                }
                Spacer()
                Text("\(model.scans.count.formatted()) snapshots").font(.callout).foregroundStyle(StorageStyle.secondaryText)
            }
            .padding(StorageStyle.pageInset)
            Divider()
            List(model.scans, selection: $model.selectedScanID) { scan in
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: statusSymbol(scan))
                        .foregroundStyle(scan.hadFullDiskAccess ? Color.secondary : StorageStyle.growth)
                        .font(.title3).frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(scan.startedAt.formatted(date: .complete, time: .shortened))
                            .fontWeight(.medium)
                        HStack(spacing: 10) {
                            Text(scan.hadFullDiskAccess ? String(localized: "\(scan.itemCount.formatted()) items") : String(localized: "Incomplete snapshot"))
                            Text(scan.scopeDescription).lineLimit(1).truncationMode(.middle)
                            if scan.errorCount > 0 {
                                Text(scan.hadFullDiskAccess ? String(localized: "\(scan.errorCount.formatted()) protected areas") : String(localized: "\(scan.errorCount.formatted()) folders denied"))
                            }
                            if scan.excludedCloudCount > 0 {
                                Text("\(scan.excludedCloudCount.formatted()) clouds excluded")
                            }
                            if !scan.usesCurrentEngine {
                                Text("Older engine, not comparable with newer snapshots")
                            }
                        }
                        .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                    }
                    Spacer(minLength: 16)
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(ByteCount.string(scan.freeSpace)).fontWeight(.medium).monospacedDigit()
                        Text("available").font(.caption).foregroundStyle(StorageStyle.secondaryText)
                    }
                }
                .padding(.vertical, 9)
                .tag(scan.id)
            }
            .listStyle(.inset)
            Divider()
            HStack(spacing: 16) {
                Label("Snapshots never keep the contents of your files.", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                Spacer()
                Button("Delete Snapshot…", role: .destructive) { scanToDelete = model.selectedScan }
                    .disabled(model.selectedScanID == nil || model.isScanning || model.isExporting)
            }
            .padding(StorageStyle.pageInset)
            .background(StorageStyle.chrome)
        }
        .confirmationDialog("Delete this snapshot?", isPresented: Binding(
            get: { scanToDelete != nil },
            set: { if !$0 { scanToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Snapshot", role: .destructive) {
                guard let id = scanToDelete?.id else { return }
                Task { await model.deleteScan(id: id) }
            }
            Button("Cancel", role: .cancel) { scanToDelete = nil }
        } message: {
            if let scan = scanToDelete {
                Text("The snapshot of \(scan.startedAt.formatted(date: .abbreviated, time: .shortened)) will be removed from the history. Files on your Mac will not be changed.")
            }
        }
    }

    private func statusSymbol(_ scan: ScanRecord) -> String {
        switch scan.status {
        case .completed: scan.hadFullDiskAccess ? "checkmark.circle" : "exclamationmark.shield"
        case .running: "clock"
        case .cancelled: "xmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }
}
