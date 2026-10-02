import SwiftUI

// DIRECTION: Refine the existing native macOS workspace, preserving its three views.
// WORLD: System surfaces, SF typography and symbols; accent for action and selection.
// TASK: Read the volume, explore a folder, understand a change, inspect its context.
// COMPOSITION: Compact command header, volume strip, three tabs, list and inspector.
// FINISH: Local build, background evidence, review and documented native components.

enum AppSection: String, CaseIterable, Identifiable {
    case occupiedSpace = "Espace occupé"
    case evolution = "Évolution"
    case history = "Historique"
    var id: Self { self }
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
            }
            Divider()
            if !model.hasLoadedHistory {
                ProgressView("Chargement de l’historique…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.scans.isEmpty && !model.isScanning {
                emptyState
            } else if model.scans.isEmpty {
                ContentUnavailableView("Analyse en cours", systemImage: "internaldrive", description: Text("Les dossiers apparaîtront à la fin du relevé. Tu peux annuler l’analyse à tout moment."))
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
        .alert("Export terminé", isPresented: Binding(
            get: { model.exportMessage != nil },
            set: { if !$0 { model.exportMessage = nil } }
        )) {
            Button("OK") { model.exportMessage = nil }
        } message: {
            Text(model.exportMessage ?? "")
        }
        .alert("Impossible de terminer l’opération", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "Une erreur est survenue. Réessaie l’opération.")
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Where The GBs?").font(.title2.weight(.semibold))
                Text("Comprendre où passe l’espace de ton Mac")
                    .font(.callout).foregroundStyle(StorageStyle.secondaryText)
            }
            Spacer(minLength: 16)
            Menu {
                Button("Le relevé et sa référence…") { model.exportScans() }
                Button("Tout l’historique…") { model.exportScans(allHistory: true) }
            } label: {
                Label(model.isExporting ? "Export en cours…" : "Exporter", systemImage: "square.and.arrow.up")
            }
            .disabled(!model.canExport)
            .help("Enregistrer les données au format JSON pour INIA")
            cloudMenu
                .fixedSize()
            if model.isScanning {
                Button("Annuler l’analyse", role: .cancel) { model.cancelScan() }
            } else if !model.hasFullDiskAccess {
                Button("Autoriser l’accès", systemImage: "lock.open") {
                    model.openFullDiskAccessSettings()
                }
                .buttonStyle(.borderedProminent)
                .help("Ouvre les réglages macOS pour accorder l’accès complet au disque.")
            } else {
                Button("Analyser le disque", systemImage: "arrow.clockwise") { model.startScan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isExporting)
                    .help("Analyser le disque (⌘R)")
            }
        }
        .controlSize(.large)
        .padding(StorageStyle.pageInset)
        .background(StorageStyle.chrome)
    }

    private var navigation: some View {
        HStack(spacing: 16) {
            Picker("Vue", selection: $selectedSection) {
                ForEach(AppSection.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 370)
            Spacer()
            if selectedSection == .occupiedSpace {
                Toggle(isOn: $showsInspector) {
                    Label("Détails", systemImage: "sidebar.right")
                }
                .toggleStyle(.button)
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showsInspector ? "Masquer les détails" : "Afficher les détails")
            }
        }
        .padding(.horizontal, StorageStyle.pageInset)
        .padding(.vertical, 12)
        .background(StorageStyle.chrome)
    }

    private var cloudMenu: some View {
        Menu {
            Toggle("Analyser les stockages cloud", isOn: Binding(
                get: { model.includeCloudStorage }, set: { model.setCloudStorageEnabled($0) }
            ))
            Divider()
            if model.cloudProviders.isEmpty {
                Text("Aucun stockage cloud détecté")
            } else {
                ForEach(model.cloudProviders) { provider in
                    Toggle(provider.name, isOn: Binding(
                        get: { model.isCloudProviderSelected(provider.name) },
                        set: { model.setCloudProvider(provider.name, included: $0) }
                    ))
                    .disabled(!model.includeCloudStorage)
                }
                Divider()
                Text("Appliqué à la prochaine analyse.")
            }
        } label: {
            Label(model.cloudSelectionSummary, systemImage: model.includeCloudStorage ? "cloud" : "cloud.slash")
        }
        .disabled(model.isScanning)
        .help("Choisir les stockages cloud inclus dans la prochaine analyse")
    }

    private var scanProgress: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 4) {
                Text(progressSummary).font(.callout.monospacedDigit())
                Text(model.progress.currentPath.isEmpty ? "Préparation du relevé…" : model.progress.currentPath)
                    .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                    .lineLimit(1).truncationMode(.middle)
                    .help(model.progress.currentPath)
            }
            Spacer(minLength: 0)
            Text("Analyse en cours").font(.callout.weight(.medium))
        }
        .padding(.horizontal, StorageStyle.pageInset)
        .padding(.vertical, 12)
        .background(StorageStyle.chrome)
        .accessibilityElement(children: .combine)
    }

    private var progressSummary: String {
        let elapsed = max(1, Int(Date().timeIntervalSince(model.scanStartedAt ?? Date())))
        let duration = elapsed >= 60 ? "\(elapsed / 60) min \(elapsed % 60) s" : "\(elapsed) s"
        return "\(model.progress.itemCount.formatted()) éléments · \(ByteCount.string(model.progress.bytesSeen)) · \(duration) · \((model.progress.itemCount / elapsed).formatted())/s"
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(model.hasFullDiskAccess ? "Où sont tes Go ?" : "Autorise l’accès à ton disque", systemImage: model.hasFullDiskAccess ? "internaldrive" : "lock.open")
                .foregroundStyle(Color(nsColor: .labelColor))
        } description: {
            if model.hasFullDiskAccess {
                Text("Une première analyse te montre ce qui occupe le disque. Elle devient ta référence pour comprendre les prochaines variations.")
                    .foregroundStyle(StorageStyle.secondaryText)
            } else {
                Text("Ajoute Where The GBs? dans Réglages Système → Confidentialité et sécurité → Accès complet au disque, puis rouvre l’application.")
                    .foregroundStyle(StorageStyle.secondaryText)
            }
        } actions: {
            VStack(spacing: 16) {
                if model.hasFullDiskAccess {
                    Button("Lancer la première analyse", systemImage: "magnifyingglass") { model.startScan() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Ouvrir les réglages macOS") { model.openFullDiskAccessSettings() }
                        .buttonStyle(.borderedProminent)
                }
                Label("Analyses manuelles · Fichiers en lecture seule", systemImage: "lock.shield")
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
                    Text("\(ByteCount.string(scan.totalCapacity)) au total")
                        .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                }
            } icon: {
                Image(systemName: "internaldrive").font(.system(size: 25, weight: .regular)).foregroundStyle(StorageStyle.secondaryText)
            }
            .frame(minWidth: 170, maxWidth: 240, alignment: .leading)
            VStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(ByteCount.string(used)) occupés").fontWeight(.medium)
                    Spacer()
                    Text("\(ByteCount.string(scan.freeSpace)) disponibles").foregroundStyle(StorageStyle.secondaryText)
                }
                .font(.callout).monospacedDigit()
                SizeBar(fraction: StorageStyle.fraction(used, of: scan.totalCapacity), height: 7)
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .trailing, spacing: 4) {
                Text("Relevé du \(scan.startedAt.formatted(date: .abbreviated, time: .omitted))")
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
                        GuidanceView(title: "Ce relevé est incomplet", message: "\(scan.errorCount.formatted()) accès refusés. Accorde l’accès complet au disque, rouvre l’app, puis relance une analyse pour créer une référence fiable.", symbol: "exclamationmark.shield", tint: StorageStyle.growth)
                        Button("Ouvrir les réglages") { model.openFullDiskAccessSettings() }
                            .padding(.horizontal, StorageStyle.pageInset).padding(.bottom, 12)
                    }
                    .background(StorageStyle.chrome)
                    Divider()
                } else if model.selectedScan != nil && model.compatibleComparisonScans.isEmpty {
                    GuidanceView(title: "Ton point de référence est prêt", message: "Déplie Users pour explorer ton dossier personnel. Une prochaine analyse avec les mêmes clouds permettra de voir ce qui a changé dans Évolution.", symbol: "checkmark.circle", tint: StorageStyle.decrease)
                    Divider()
                }
                HStack(spacing: 12) {
                    ScanPicker(title: "Relevé", scans: model.completedScans, selection: $model.selectedScanID)
                        .frame(maxWidth: 310)
                    Spacer(minLength: 0)
                    Text("Du plus lourd au plus léger").font(.caption).foregroundStyle(StorageStyle.secondaryText)
                }
                .padding(.horizontal, StorageStyle.pageInset).padding(.vertical, 12)
                Divider()
                HStack {
                    Text("Dossiers et fichiers")
                    Spacer()
                    Text("Sur le disque")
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
                        ProgressView("Chargement du relevé…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(StorageStyle.canvas)
                    } else if model.rootEntries.isEmpty {
                        ContentUnavailableView("Aucun élément à afficher", systemImage: "folder", description: Text("Choisis un relevé terminé pour explorer le disque."))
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
                Label("Variations depuis le \(reference.startedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: "arrow.left.arrow.right")
            }
            if let scan = model.selectedScan {
                HStack(spacing: 14) {
                    if scan.hadFullDiskAccess && scan.errorCount > 0 {
                        Label("\(scan.errorCount.formatted()) zones protégées", systemImage: "shield.lefthalf.filled")
                            .help("macOS garde certaines zones inaccessibles, même avec l’accès complet au disque.")
                    }
                    if scan.excludedCloudCount > 0 {
                        Label("\(scan.excludedCloudCount.formatted()) clouds non mesurés", systemImage: "cloud.slash")
                            .help("Ces fournisseurs sont visibles, mais leur contenu n’a pas été parcouru.")
                    }
                    Spacer(minLength: 0)
                }
            }
            if let scan = model.selectedScan {
                Text("Moins de \(ByteCount.string(scan.minimumRecordedSize)) : éléments regroupés dans leur dossier.")
                if !scan.usesCurrentEngine {
                    Label("Relevé d’une version précédente du moteur : il n’est pas comparé aux nouveaux relevés.", systemImage: "clock.arrow.circlepath")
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
                            Text("Chargement du dossier…").font(.callout).foregroundStyle(StorageStyle.secondaryText)
                        }.padding(.vertical, 6)
                    } else {
                        ForEach(children) { child in
                            EntryDisclosureRow(entry: child, parentSize: entry.allocatedSize)
                        }
                        if hasLoaded && children.isEmpty {
                            Text("Aucun élément enregistré dans ce dossier")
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
                Button("Afficher dans le Finder") { model.reveal(entry.path) }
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
                .help(entry.isRemoved ? "\(entry.path)\nAbsent de ce relevé : supprimé, déplacé ou devenu trop petit pour être enregistré." : entry.path)
            if entry.isRemoved {
                Text("Disparu").font(.caption).foregroundStyle(StorageStyle.secondaryText)
            }
            if entry.readError != nil && entry.kind != .excludedCloud {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(isSelected ? Color.primary : StorageStyle.growth)
                    .help(entry.readError ?? "Élément partiellement inaccessible")
                    .accessibilityLabel("Accès partiel")
            }
            Spacer(minLength: 8)
            if let delta = entry.delta, delta != 0 {
                DeltaLabel(bytes: delta, isSelected: isSelected).font(.caption)
            } else if entry.isMeasured && !entry.isRemoved {
                SizeBar(fraction: StorageStyle.fraction(entry.allocatedSize, of: parentSize), tint: isSelected ? .primary : .accentColor)
                    .frame(width: 52)
                    .help("\(Int(StorageStyle.fraction(entry.allocatedSize, of: parentSize) * 100)) % du dossier parent, ou du volume à la racine")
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
