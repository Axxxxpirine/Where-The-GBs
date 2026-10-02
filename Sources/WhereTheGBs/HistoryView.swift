import SwiftUI

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var scanToDelete: ScanRecord?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Tes relevés").font(.title3.weight(.semibold))
                    Text("Sélectionne une analyse pour retrouver l’état du disque à cette date.")
                        .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                }
                Spacer()
                Text("\(model.scans.count.formatted()) relevés").font(.callout).foregroundStyle(StorageStyle.secondaryText)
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
                            Text(scan.hadFullDiskAccess ? "\(scan.itemCount.formatted()) éléments" : "Relevé incomplet")
                            Text(scan.scopeDescription).lineLimit(1).truncationMode(.middle)
                            if scan.errorCount > 0 {
                                Text("\(scan.errorCount.formatted()) \(scan.hadFullDiskAccess ? "zones protégées" : "accès refusés")")
                            }
                            if scan.excludedCloudCount > 0 {
                                Text("\(scan.excludedCloudCount.formatted()) clouds exclus")
                            }
                            if !scan.usesCurrentEngine {
                                Text("Ancien moteur, non comparable aux nouveaux relevés")
                            }
                        }
                        .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                    }
                    Spacer(minLength: 16)
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(ByteCount.string(scan.freeSpace)).fontWeight(.medium).monospacedDigit()
                        Text("disponibles").font(.caption).foregroundStyle(StorageStyle.secondaryText)
                    }
                }
                .padding(.vertical, 9)
                .tag(scan.id)
            }
            .listStyle(.inset)
            Divider()
            HStack(spacing: 16) {
                Label("Les relevés ne conservent pas le contenu de tes fichiers.", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                Spacer()
                Button("Supprimer le relevé…", role: .destructive) { scanToDelete = model.selectedScan }
                    .disabled(model.selectedScanID == nil || model.isScanning || model.isExporting)
            }
            .padding(StorageStyle.pageInset)
            .background(StorageStyle.chrome)
        }
        .confirmationDialog("Supprimer ce relevé ?", isPresented: Binding(
            get: { scanToDelete != nil },
            set: { if !$0 { scanToDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Supprimer le relevé", role: .destructive) {
                guard let id = scanToDelete?.id else { return }
                Task { await model.deleteScan(id: id) }
            }
            Button("Annuler", role: .cancel) { scanToDelete = nil }
        } message: {
            if let scan = scanToDelete {
                Text("Le relevé du \(scan.startedAt.formatted(date: .abbreviated, time: .shortened)) sera supprimé de l’historique. Les fichiers du Mac ne seront pas modifiés.")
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
