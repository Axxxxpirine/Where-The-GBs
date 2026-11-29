import SwiftUI

struct EvolutionView: View {
    @EnvironmentObject private var model: AppModel
    @State private var filter = ChangeFilter.all
    @State private var selectedChange: String?

    private enum ChangeFilter: CaseIterable, Identifiable {
        case all, growth, decrease
        var id: Self { self }

        var title: String {
            switch self {
            case .all: String(localized: "All")
            case .growth: String(localized: "Increases")
            case .decrease: String(localized: "Decreases")
            }
        }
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
                ProgressView("Loading comparison…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let current = model.selectedScan, let previous = model.comparisonScan {
                comparisonSummary(current: current, previous: previous)
                Divider()
                HStack {
                    Picker("Changes shown", selection: $filter) {
                        ForEach(ChangeFilter.allCases) { item in Text(item.title).tag(item) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 280)
                    Spacer()
                    Text("\(filteredChanges.count.formatted()) changes shown")
                        .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                }
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 12)
                if model.changes.isEmpty {
                    ContentUnavailableView("No measured changes", systemImage: "equal.circle", description: Text("Measured items have the same size in both snapshots."))
                        .frame(maxHeight: .infinity)
                } else if filteredChanges.isEmpty {
                    ContentUnavailableView("No changes in this direction", systemImage: "line.3.horizontal.decrease.circle", description: Text("Choose “All” to show the other changes between these snapshots."))
                        .frame(maxHeight: .infinity)
                } else {
                    changesTable
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                    Text("Up to 500 changes. Folders include their children, so rows do not add up. “Appeared” or “Disappeared”: the item is new or deleted, or too small to be recorded in the other snapshot.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 12)
                .background(StorageStyle.chrome)
            } else {
                ContentUnavailableView {
                    Label("A reference, then a comparison", systemImage: "arrow.left.arrow.right")
                } description: {
                    Text(model.compatibleComparisonScans.isEmpty
                        ? String(localized: "Keep using your Mac. When available space changes, scan again with the same cloud selection to see what grew or shrank.")
                        : String(localized: "Choose the reference snapshot to compare with the observed snapshot."))
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var comparisonPickers: some View {
        HStack(spacing: 20) {
            ScanPicker(title: String(localized: "Reference"), scans: model.compatibleComparisonScans, selection: $model.comparisonScanID)
                .frame(maxWidth: 350)
            Image(systemName: "arrow.right").foregroundStyle(StorageStyle.secondaryText).accessibilityHidden(true)
            ScanPicker(title: String(localized: "Observed snapshot"), scans: model.completedScans, selection: $model.selectedScanID)
                .frame(maxWidth: 370)
            Spacer(minLength: 0)
        }
        .padding(StorageStyle.pageInset)
    }

    private func comparisonSummary(current: ScanRecord, previous: ScanRecord) -> some View {
        let freeDelta = current.freeSpace - previous.freeSpace
        return HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Label(freeDelta < 0 ? String(localized: "\(ByteCount.string(-freeDelta)) less free space") : freeDelta > 0 ? String(localized: "\(ByteCount.string(freeDelta)) more free space") : String(localized: "Free space unchanged"), systemImage: "internaldrive")
                    .font(.headline).monospacedDigit()
                Text("From \(ByteCount.string(previous.freeSpace)) to \(ByteCount.string(current.freeSpace)) available")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText).monospacedDigit()
            }
            Spacer(minLength: 0)
            Text("The changes below cover measured items. They can differ from the volume’s free space.")
                .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                .frame(maxWidth: 350, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(StorageStyle.pageInset)
        .background(StorageStyle.chrome)
    }

    private func stateLabel(_ state: StorageChange.State) -> String {
        switch state {
        case .added: String(localized: "Appeared")
        case .removed: String(localized: "Disappeared")
        case .changed: String(localized: "Changed")
        }
    }

    private func stateHelp(_ state: StorageChange.State) -> String {
        switch state {
        case .added: String(localized: "Missing from the reference snapshot: the item is new, or was too small to be recorded there.")
        case .removed: String(localized: "Missing from the observed snapshot: the item was deleted or moved, or became too small to be recorded.")
        case .changed: String(localized: "Present in both snapshots.")
        }
    }

    private var changesTable: some View {
        Table(filteredChanges, selection: $selectedChange) {
            TableColumn("Folder or file") { change in
                HStack(spacing: 10) {
                    Image(systemName: change.kind.symbolName).foregroundStyle(StorageStyle.secondaryText).frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.name).lineLimit(1).truncationMode(.middle)
                        Text(change.path).font(.caption).foregroundStyle(StorageStyle.secondaryText)
                            .lineLimit(1).truncationMode(.middle)
                        if change.sharedSize > 0 {
                            Label("Including \(ByteCount.string(change.sharedSize)) shared with a clone", systemImage: "square.on.square")
                                .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                                .help("APFS copy: these blocks are already counted for another file and use disk space only once.")
                        }
                    }
                }
                .padding(.vertical, 5)
                .help(change.path)
                .contextMenu {
                    Button("Show in Finder") { model.reveal(change.path) }
                        .disabled(change.state == .removed)
                }
            }
            .width(min: 220, ideal: 420)
            TableColumn("Status") { change in
                Text(stateLabel(change.state))
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                    .help(stateHelp(change.state))
            }
            .width(80)
            TableColumn("Before") { change in
                Text(change.state == .added
                    ? StorageStyle.belowThreshold(model.comparisonScan?.minimumRecordedSize ?? 0)
                    : StorageStyle.size(change.previousSize))
                    .monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(100)
            TableColumn("After") { change in
                Text(change.state == .removed
                    ? StorageStyle.belowThreshold(model.selectedScan?.minimumRecordedSize ?? 0)
                    : StorageStyle.size(change.currentSize))
                    .monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(100)
            TableColumn("Change") { change in
                DeltaLabel(bytes: change.delta, isSelected: selectedChange == change.id).font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(130)
        }
    }
}
