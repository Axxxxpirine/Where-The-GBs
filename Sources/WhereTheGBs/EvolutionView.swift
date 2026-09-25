import SwiftUI

struct EvolutionView: View {
    @EnvironmentObject private var model: AppModel
    @State private var filter = ChangeFilter.all
    @State private var selectedChange: String?

    private enum ChangeFilter: String, CaseIterable, Identifiable {
        case all = "Tout"
        case growth = "En hausse"
        case decrease = "En baisse"
        var id: Self { self }
    }

    private var filteredChanges: [StorageChange] {
        model.changes.filter { change in
            switch filter {
            case .all: true
            case .growth: change.delta > 0
            case .decrease: change.delta < 0
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            comparisonPickers
            Divider()
            if model.isLoadingSelection {
                ProgressView("Chargement de la comparaison…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let current = model.selectedScan, let previous = model.comparisonScan {
                comparisonSummary(current: current, previous: previous)
                Divider()
                HStack {
                    Picker("Variations affichées", selection: $filter) {
                        ForEach(ChangeFilter.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 280)
                    Spacer()
                    Text("\(filteredChanges.count.formatted()) variations affichées")
                        .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                }
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 12)
                if model.changes.isEmpty {
                    ContentUnavailableView("Aucune variation mesurée", systemImage: "equal.circle", description: Text("Les éléments mesurés ont la même taille dans ces deux relevés."))
                        .frame(maxHeight: .infinity)
                } else if filteredChanges.isEmpty {
                    ContentUnavailableView("Aucune variation dans ce sens", systemImage: "line.3.horizontal.decrease.circle", description: Text("Choisis « Tout » pour afficher les autres variations de ces relevés."))
                        .frame(maxHeight: .infinity)
                } else {
                    changesTable
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                    Text("Jusqu’à 500 variations. Les dossiers incluent leurs enfants : les lignes ne s’additionnent pas. « Apparu » ou « Disparu » : élément nouveau ou supprimé, ou trop petit pour être enregistré dans l’autre relevé.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 12)
                .background(StorageStyle.chrome)
            } else {
                ContentUnavailableView {
                    Label("Une référence, puis une comparaison", systemImage: "arrow.left.arrow.right")
                } description: {
                    Text(model.compatibleComparisonScans.isEmpty
                        ? "Continue à utiliser ton Mac. Quand l’espace disponible change, relance une analyse avec la même sélection de clouds. Tu pourras alors voir ce qui a grossi ou diminué."
                        : "Choisis le relevé de référence à comparer avec le relevé observé.")
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var comparisonPickers: some View {
        HStack(spacing: 20) {
            ScanPicker(title: "Référence", scans: model.compatibleComparisonScans, selection: $model.comparisonScanID)
                .frame(maxWidth: 350)
            Image(systemName: "arrow.right").foregroundStyle(StorageStyle.secondaryText).accessibilityHidden(true)
            ScanPicker(title: "Relevé observé", scans: model.completedScans, selection: $model.selectedScanID)
                .frame(maxWidth: 370)
            Spacer(minLength: 0)
        }
        .padding(StorageStyle.pageInset)
    }

    private func comparisonSummary(current: ScanRecord, previous: ScanRecord) -> some View {
        let freeDelta = current.freeSpace - previous.freeSpace
        return HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Label(freeDelta < 0 ? "\(ByteCount.string(-freeDelta)) d’espace libre en moins" : freeDelta > 0 ? "\(ByteCount.string(freeDelta)) d’espace libre en plus" : "Espace libre inchangé", systemImage: "internaldrive")
                    .font(.headline).monospacedDigit()
                Text("De \(ByteCount.string(previous.freeSpace)) à \(ByteCount.string(current.freeSpace)) disponibles")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText).monospacedDigit()
            }
            Spacer(minLength: 0)
            Text("Les variations ci-dessous concernent les éléments mesurés. Elles peuvent différer de l’espace libre du volume.")
                .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                .frame(maxWidth: 350, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(StorageStyle.pageInset)
        .background(StorageStyle.chrome)
    }

    private func stateLabel(_ state: StorageChange.State) -> String {
        switch state {
        case .added: "Apparu"
        case .removed: "Disparu"
        case .changed: "Modifié"
        }
    }

    private func stateHelp(_ state: StorageChange.State) -> String {
        switch state {
        case .added: "Absent du relevé de référence : élément nouveau, ou trop petit pour y être enregistré."
        case .removed: "Absent du relevé observé : élément supprimé ou déplacé, ou devenu trop petit pour être enregistré."
        case .changed: "Présent dans les deux relevés."
        }
    }

    private var changesTable: some View {
        Table(filteredChanges, selection: $selectedChange) {
            TableColumn("Dossier ou fichier") { change in
                HStack(spacing: 10) {
                    Image(systemName: change.kind.symbolName).foregroundStyle(StorageStyle.secondaryText).frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.name).lineLimit(1).truncationMode(.middle)
                        Text(change.path).font(.caption).foregroundStyle(StorageStyle.secondaryText)
                            .lineLimit(1).truncationMode(.middle)
                        if change.sharedSize > 0 {
                            Label("Dont \(ByteCount.string(change.sharedSize)) partagés avec un clone", systemImage: "square.on.square")
                                .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                                .help("Copie APFS : ces blocs sont déjà comptés pour un autre fichier et n’occupent le disque qu’une fois.")
                        }
                    }
                }
                .padding(.vertical, 5)
                .help(change.path)
                .contextMenu {
                    Button("Afficher dans le Finder") { model.reveal(change.path) }
                        .disabled(change.state == .removed)
                }
            }
            .width(min: 220, ideal: 420)
            TableColumn("État") { change in
                Text(stateLabel(change.state))
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                    .help(stateHelp(change.state))
            }
            .width(80)
            TableColumn("Avant") { change in
                Text(change.state == .added
                    ? StorageStyle.belowThreshold(model.comparisonScan?.minimumRecordedSize ?? 0)
                    : StorageStyle.size(change.previousSize))
                    .monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(100)
            TableColumn("Après") { change in
                Text(change.state == .removed
                    ? StorageStyle.belowThreshold(model.selectedScan?.minimumRecordedSize ?? 0)
                    : StorageStyle.size(change.currentSize))
                    .monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(100)
            TableColumn("Variation") { change in
                DeltaLabel(bytes: change.delta, isSelected: selectedChange == change.id).font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(130)
        }
    }
}
