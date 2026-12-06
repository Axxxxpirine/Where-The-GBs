import SwiftUI

// DIRECTION: Refine the existing native macOS workspace, preserving its three views.
// WORLD: System surfaces, SF typography and symbols; accent for action and selection.
// TASK: Read the volume, explore a folder, understand a change, inspect its context.
// COMPOSITION: Compact command header, volume strip, three tabs, list and inspector.
// FINISH: Local build, background evidence, review and documented native components.

enum AppSection: CaseIterable, Identifiable {
    case occupiedSpace, evolution, history
    var id: Self { self }

    var title: String {
        switch self {
        case .occupiedSpace: String(localized: "Disk Usage")
        case .evolution: String(localized: "Changes")
        case .history: String(localized: "History")
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedSection: AppSection = .occupiedSpace
    @State private var showsInspector = true

    init(initialSection: AppSection = .occupiedSpace) {
        _selectedSection = State(initialValue: initialSection)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let scan = model.selectedScan {
                VolumeSummaryView(scan: scan)
            }
            if model.isScanning {
                scanProgress
            } else if let status = model.backgroundStatus {
                backgroundProgress(status)
            }
            Divider()
            if !model.hasLoadedHistory {
                ProgressView("Loading history…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.scans.isEmpty && !model.isScanBusy {
                emptyState
            } else if model.scans.isEmpty {
                ContentUnavailableView("Scan in progress", systemImage: "internaldrive", description: Text("Folders will appear when the scan finishes. You can cancel it at any time."))
                    .frame(maxHeight: .infinity)
            } else {
                navigation
                Divider()
                switch selectedSection {
                case .occupiedSpace:
                    OccupiedSpaceView(showsInspector: showsInspector)
                case .evolution:
                    EvolutionView()
                case .history:
                    HistoryView()
                }
            }
        }
        .frame(minWidth: 980, minHeight: 680)
        .background(StorageStyle.canvas)
        .task { await model.start() }
        .alert("Export complete", isPresented: Binding(
            get: { model.exportMessage != nil },
            set: { if !$0 { model.exportMessage = nil } }
        )) {
            Button("OK") { model.exportMessage = nil }
        } message: {
            Text(model.exportMessage ?? "")
        }
        .alert("The operation could not be completed", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? String(localized: "Something went wrong. Please try again."))
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Where The GBs?").font(.title2.weight(.semibold))
                Text("See where your Mac’s space goes")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
            }
            Spacer(minLength: 16)
            Menu {
                Button("This Snapshot and Its Reference…") { model.exportScans() }
                Button("Entire History…") { model.exportScans(allHistory: true) }
            } label: {
                Label(model.isExporting ? String(localized: "Exporting…") : String(localized: "Export"), systemImage: "square.and.arrow.up")
            }
            .disabled(!model.canExport)
            .help("Save the data as JSON")
            cloudMenu
                .fixedSize()
            if model.isScanning {
                Button("Cancel Scan", role: .cancel) { model.cancelScan() }
            } else if model.backgroundStatus != nil {
                Button("Cancel Scan", role: .cancel) { model.cancelBackgroundScan() }
            } else if !model.hasFullDiskAccess {
                Button("Grant Access", systemImage: "lock.open") {
                    model.openFullDiskAccessSettings()
                }
                .buttonStyle(.borderedProminent)
                .help("Opens macOS settings to grant Full Disk Access.")
            } else {
                Button("Scan Disk", systemImage: "arrow.clockwise") { model.startScan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isExporting)
                    .help("Scan Disk (⌘R)")
            }
        }
        .controlSize(.large)
        .padding(StorageStyle.pageInset)
        .background(StorageStyle.chrome)
    }

    private var navigation: some View {
        HStack(spacing: 16) {
            Picker("View", selection: $selectedSection) {
                ForEach(AppSection.allCases) { section in
                    Text(section.title).tag(section)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 370)
            Spacer()
            if selectedSection == .occupiedSpace {
                Toggle(isOn: $showsInspector) {
                    Label("Details", systemImage: "sidebar.right")
                }
                .toggleStyle(.button)
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showsInspector ? String(localized: "Hide Details") : String(localized: "Show Details"))
            }
        }
        .padding(.horizontal, StorageStyle.pageInset)
        .padding(.vertical, 12)
        .background(StorageStyle.chrome)
    }

    private var cloudMenu: some View {
        Menu {
            Toggle("Scan Cloud Storage", isOn: Binding(
                get: { model.includeCloudStorage }, set: { model.setCloudStorageEnabled($0) }
            ))
            Divider()
            if model.cloudProviders.isEmpty {
                Text("No cloud storage found")
            } else {
                ForEach(model.cloudProviders) { provider in
                    Toggle(provider.name, isOn: Binding(
                        get: { model.isCloudProviderSelected(provider.name) },
                        set: { model.setCloudProvider(provider.name, included: $0) }
                    ))
                    .disabled(!model.includeCloudStorage)
                }
                Divider()
                Text("Applies to the next scan.")
            }
        } label: {
            Label(model.cloudSelectionSummary, systemImage: model.includeCloudStorage ? "cloud" : "cloud.slash")
        }
        .disabled(model.isScanBusy)
        .help("Choose the cloud storage included in the next scan")
    }

    private var scanProgress: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(progressSummary).font(.callout.monospacedDigit())
                Text(model.progress.currentPath.isEmpty ? String(localized: "Preparing the scan…") : model.progress.currentPath)
                    .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                    .lineLimit(1).truncationMode(.middle)
                    .help(model.progress.currentPath)
            }
            Spacer(minLength: 0)
            Text("Scan in progress").font(.callout.weight(.medium))
        }
        .padding(.horizontal, StorageStyle.pageInset)
        .padding(.vertical, 12)
        .background(StorageStyle.chrome)
        .accessibilityElement(children: .combine)
    }

    /// A scan from another process: counters only, never the current path.
    private func backgroundProgress(_ status: ScanStatus) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(backgroundSummary(status)).font(.callout.monospacedDigit())
                Text(status.origin == .agent
                     ? String(localized: "Started by an AI agent. The snapshot will appear when the scan finishes.")
                     : String(localized: "Started in another window. The snapshot will appear when the scan finishes."))
                    .font(.caption).foregroundStyle(StorageStyle.secondaryText)
            }
            Spacer(minLength: 0)
            Text("Scan in progress in the background").font(.callout.weight(.medium))
        }
        .padding(.horizontal, StorageStyle.pageInset)
        .padding(.vertical, 12)
        .background(StorageStyle.chrome)
        .accessibilityElement(children: .combine)
    }

    private func backgroundSummary(_ status: ScanStatus) -> String {
        let elapsed = max(1, Int(Date().timeIntervalSince(status.startedAt)))
        let duration = elapsed >= 60 ? "\(elapsed / 60) min \(elapsed % 60) s" : "\(elapsed) s"
        return String(localized: "\(status.itemCount.formatted()) items · \(ByteCount.string(status.bytesSeen)) · \(duration)")
    }

    private var progressSummary: String {
        let elapsed = max(1, Int(Date().timeIntervalSince(model.scanStartedAt ?? Date())))
        let duration = elapsed >= 60 ? "\(elapsed / 60) min \(elapsed % 60) s" : "\(elapsed) s"
        return String(localized: "\(model.progress.itemCount.formatted()) items · \(ByteCount.string(model.progress.bytesSeen)) · \(duration) · \((model.progress.itemCount / elapsed).formatted())/s")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(model.hasFullDiskAccess ? String(localized: "Where did your GBs go?") : String(localized: "Allow access to your disk"), systemImage: model.hasFullDiskAccess ? "internaldrive" : "lock.open")
                .foregroundStyle(Color(nsColor: .labelColor))
        } description: {
            if model.hasFullDiskAccess {
                Text("A first scan shows what takes up your disk. It becomes your reference for understanding future changes.")
                    .foregroundStyle(StorageStyle.secondaryText)
            } else {
                Text("Add Where The GBs? in System Settings → Privacy & Security → Full Disk Access, then reopen the app.")
                    .foregroundStyle(StorageStyle.secondaryText)
            }
        } actions: {
            VStack(spacing: 16) {
                if model.hasFullDiskAccess {
                    Button("Run First Scan", systemImage: "magnifyingglass") { model.startScan() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Open macOS Settings") { model.openFullDiskAccessSettings() }
                        .buttonStyle(.borderedProminent)
                }
                Label("Manual scans · Files are read-only", systemImage: "lock.shield")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct VolumeSummaryView: View {
    let scan: ScanRecord
    private var used: Int64 { max(0, scan.totalCapacity - scan.freeSpace) }

    var body: some View {
        HStack(spacing: 24) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(scan.volumeName).font(.headline).lineLimit(1)
                    Text("\(ByteCount.string(scan.totalCapacity)) total")
                        .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                }
            } icon: {
                Image(systemName: "internaldrive").font(.system(size: 25, weight: .regular)).foregroundStyle(StorageStyle.secondaryText)
            }
            .frame(minWidth: 170, maxWidth: 240, alignment: .leading)
            VStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(ByteCount.string(used)) used").fontWeight(.medium)
                    Spacer()
                    Text("\(ByteCount.string(scan.freeSpace)) available").foregroundStyle(StorageStyle.secondaryText)
                }
                .font(.callout).monospacedDigit()
                SizeBar(fraction: StorageStyle.fraction(used, of: scan.totalCapacity), height: 7)
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .trailing, spacing: 4) {
                Text("Snapshot of \(scan.startedAt.formatted(date: .abbreviated, time: .omitted))")
                Text(scan.startedAt.formatted(date: .omitted, time: .shortened)).foregroundStyle(StorageStyle.secondaryText)
            }
            .font(.callout)
            .fixedSize()
        }
        .padding(.horizontal, StorageStyle.pageInset)
        .padding(.bottom, 18)
        .padding(.top, 4)
        .background(StorageStyle.chrome)
    }
}

struct OccupiedSpaceView: View {
    @EnvironmentObject private var model: AppModel
    var showsInspector = true

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                if let scan = model.selectedScan, !scan.hadFullDiskAccess {
                    VStack(alignment: .leading, spacing: 0) {
                        GuidanceView(title: String(localized: "This snapshot is incomplete"), message: String(localized: "\(scan.errorCount.formatted()) folders were denied. Grant Full Disk Access, reopen the app, then scan again to create a reliable reference."), symbol: "exclamationmark.shield", tint: StorageStyle.growth)
                        Button("Open Settings") { model.openFullDiskAccessSettings() }
                            .padding(.horizontal, StorageStyle.pageInset).padding(.bottom, 12)
                    }
                    .background(StorageStyle.chrome)
                    Divider()
                } else if model.selectedScan != nil && model.compatibleComparisonScans.isEmpty {
                    GuidanceView(title: String(localized: "Your reference is ready"), message: String(localized: "Expand Users to explore your home folder. A later scan with the same clouds will show what changed in the Changes tab."), symbol: "checkmark.circle", tint: StorageStyle.decrease)
                    Divider()
                }
                HStack(spacing: 12) {
                    ScanPicker(title: String(localized: "Snapshot"), scans: model.completedScans, selection: $model.selectedScanID)
                        .frame(maxWidth: 310)
                    Spacer(minLength: 0)
                    Text("Largest first").font(.caption).foregroundStyle(StorageStyle.secondaryText)
                }
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 12)
                Divider()
                HStack {
                    Text("Folders and files")
                    Spacer()
                    Text("On disk")
                }
                .font(.caption.weight(.medium)).foregroundStyle(StorageStyle.secondaryText)
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 8)
                List(selection: $model.selectedEntry) {
                    ForEach(model.rootEntries) { entry in
                        EntryDisclosureRow(entry: entry, parentSize: model.selectedScan?.totalCapacity ?? 0)
                    }
                }
                .id("\(model.selectedScanID?.uuidString ?? "none")-\(model.comparisonScanID?.uuidString ?? "none")")
                .listStyle(.inset)
                .background(StorageStyle.canvas)
                .overlay {
                    if model.isLoadingSelection {
                        ProgressView("Loading snapshot…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(StorageStyle.canvas)
                    } else if model.rootEntries.isEmpty {
                        ContentUnavailableView("Nothing to show", systemImage: "folder", description: Text("Choose a completed snapshot to explore the disk."))
                    }
                }
                Divider()
                scopeFooter
            }
            .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
            if showsInspector {
                InspectorView(entry: model.selectedEntry)
                    .frame(minWidth: 280, idealWidth: StorageStyle.inspectorWidth, maxWidth: 400, maxHeight: .infinity)
            }
        }
    }

    private var scopeFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reference = model.comparisonScan {
                Label("Changes since \(reference.startedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: "arrow.left.arrow.right")
            }
            if let scan = model.selectedScan {
                HStack(spacing: 14) {
                    if scan.hadFullDiskAccess && scan.errorCount > 0 {
                        Label("\(scan.errorCount.formatted()) protected areas", systemImage: "shield.lefthalf.filled")
                            .help("macOS keeps some areas inaccessible, even with Full Disk Access.")
                    }
                    if scan.excludedCloudCount > 0 {
                        Label("\(scan.excludedCloudCount.formatted()) clouds not measured", systemImage: "cloud.slash")
                            .help("These providers are visible, but their contents were not scanned.")
                    }
                    Spacer(minLength: 0)
                }
            }
            if let scan = model.selectedScan {
                Text("Under \(ByteCount.string(scan.minimumRecordedSize)): items are grouped in their folder.")
                if !scan.usesCurrentEngine {
                    Label("Snapshot from an earlier engine version: it is not compared with newer snapshots.", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        .font(.caption).foregroundStyle(StorageStyle.secondaryText)
        .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 10)
        .background(StorageStyle.chrome)
    }
}

struct EntryDisclosureRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry
    let parentSize: Int64
    @State private var isExpanded = false
    @State private var children: [StorageEntry] = []
    @State private var isLoading = false
    @State private var hasLoaded = false

    init(entry: StorageEntry, parentSize: Int64) {
        self.entry = entry
        self.parentSize = parentSize
        _isExpanded = State(initialValue: entry.parentPath == nil)
    }

    var body: some View {
        Group {
            if entry.canExpand {
                DisclosureGroup(isExpanded: $isExpanded) {
                    if isLoading {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini)
                            Text("Loading folder…").font(.callout).foregroundStyle(StorageStyle.secondaryText)
                        }.padding(.vertical, 6)
                    } else {
                        ForEach(children) { child in
                            EntryDisclosureRow(entry: child, parentSize: entry.allocatedSize)
                        }
                        if hasLoaded && children.isEmpty {
                            Text("No recorded items in this folder")
                                .font(.callout).foregroundStyle(StorageStyle.secondaryText).padding(.vertical, 6)
                        }
                    }
                } label: {
                    EntryRow(entry: entry, parentSize: parentSize)
                }
                .onChange(of: isExpanded) { _, expanded in
                    guard expanded, !hasLoaded else { return }
                    Task { await loadChildren() }
                }
                .task {
                    if isExpanded && !hasLoaded { await loadChildren() }
                }
            } else {
                EntryRow(entry: entry, parentSize: parentSize)
            }
        }
        .tag(entry)
        .contextMenu {
            if entry.canReveal {
                Button("Show in Finder") { model.reveal(entry.path) }
            }
        }
    }

    private func loadChildren() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            children = try await model.loadChildren(of: entry)
            hasLoaded = true
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

struct EntryRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry
    let parentSize: Int64
    private var isSelected: Bool { model.selectedEntry?.id == entry.id }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: entry.kind.symbolName)
                .foregroundStyle(isSelected ? Color.primary : entry.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(entry.name.isEmpty ? entry.path : entry.name)
                .lineLimit(1).truncationMode(.middle)
                .foregroundStyle(entry.isRemoved && !isSelected ? StorageStyle.secondaryText : Color.primary)
                .help(entry.isRemoved ? String(localized: "\(entry.path)\nMissing from this snapshot: deleted, moved or now too small to be recorded.") : entry.path)
            if entry.isRemoved {
                Text("Disappeared").font(.caption).foregroundStyle(StorageStyle.secondaryText)
            }
            if entry.readError != nil && entry.kind != .excludedCloud {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(isSelected ? Color.primary : StorageStyle.growth)
                    .help(entry.readError ?? String(localized: "Partly inaccessible item"))
                    .accessibilityLabel("Partial access")
            }
            Spacer(minLength: 8)
            if let delta = entry.delta, delta != 0 {
                DeltaLabel(bytes: delta, isSelected: isSelected).font(.caption)
            } else if entry.isMeasured && !entry.isRemoved {
                SizeBar(fraction: StorageStyle.fraction(entry.allocatedSize, of: parentSize), tint: isSelected ? .primary : .accentColor)
                    .frame(width: 52)
                    .help("\(Int(StorageStyle.fraction(entry.allocatedSize, of: parentSize) * 100))% of the parent folder, or of the volume at the root")
            }
            Text(StorageStyle.size(of: entry))
                .monospacedDigit().fontWeight(.medium)
                .frame(width: 100, alignment: .trailing)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
