import SwiftUI

private enum AppSection: Hashable {
    case occupiedSpace
    case evolution
    case history
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedSection: AppSection = .occupiedSpace

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.scans.isEmpty && !model.isScanning {
                emptyState
            } else {
                VStack(spacing: 0) {
                    Picker("Vue", selection: $selectedSection) {
                        Text("Espace occupé").tag(AppSection.occupiedSpace)
                        Text("Évolution").tag(AppSection.evolution)
                        Text("Historique").tag(AppSection.history)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 300)
                    .padding(.vertical, 10)

                    Divider()

                    switch selectedSection {
                    case .occupiedSpace:
                        OccupiedSpaceView()
                    case .evolution:
                        EvolutionView()
                    case .history:
                        HistoryView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 980, minHeight: 680)
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await model.start() }
        .onChange(of: model.selectedScanID) { _, _ in
            Task { await model.reloadSelection() }
        }
        .onChange(of: model.comparisonScanID) { _, _ in
            Task { await model.reloadSelection() }
        }
        .alert("Where The GBs?", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "Une erreur est survenue.")
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Where The GBs?")
                    .font(.title2.weight(.semibold))
                if let scan = model.selectedScan {
                    Text("\(scan.volumeName) · \(ByteCount.string(scan.freeSpace)) disponibles sur \(ByteCount.string(scan.totalCapacity))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Comprendre où passe l’espace de ton Mac")
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            cloudMenu

            if model.isScanning {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(progressSummary)
                        .font(.caption.monospacedDigit())
                    Text(model.progress.currentPath)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 300)
                }
                ProgressView()
                    .controlSize(.small)
                Button("Annuler", role: .cancel) { model.cancelScan() }
            } else if !model.fullDiskAccessLikelyGranted {
                Button("Autoriser l’accès", systemImage: "lock.open") {
                    model.openFullDiskAccessSettings()
                }
                .buttonStyle(.borderedProminent)
                .help("Ouvre les réglages macOS. L’autorisation doit être accordée manuellement.")
            } else {
                Button("Analyser le disque", systemImage: "magnifyingglass") {
                    model.startScan()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r", modifiers: [.command])
            }
        }
        .padding(18)
    }

    private var cloudMenu: some View {
        Menu {
            Toggle("Analyser les stockages cloud", isOn: Binding(
                get: { model.includeCloudStorage },
                set: { model.setCloudStorageEnabled($0) }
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
                }
                Divider()
                Text("Les clouds non cochés seront signalés sans être parcourus.")
            }
        } label: {
            Label(model.cloudSelectionSummary, systemImage: model.includeCloudStorage ? "cloud" : "cloud.slash")
        }
        .disabled(model.isScanning)
        .help("Choisir les stockages cloud inclus dans la prochaine analyse")
    }

    private var progressSummary: String {
        guard let start = model.scanStartedAt else {
            return "\(model.progress.itemCount.formatted()) éléments · \(ByteCount.string(model.progress.bytesSeen))"
        }
        let elapsed = max(1, Int(Date().timeIntervalSince(start)))
        let elapsedText: String
        if elapsed >= 3_600 {
            elapsedText = "\(elapsed / 3_600) h \((elapsed % 3_600) / 60) min"
        } else if elapsed >= 60 {
            elapsedText = "\(elapsed / 60) min \(elapsed % 60) s"
        } else {
            elapsedText = "\(elapsed) s"
        }
        let rate = model.progress.itemCount / elapsed
        return "\(model.progress.itemCount.formatted()) éléments · \(ByteCount.string(model.progress.bytesSeen)) · \(elapsedText) · \(rate.formatted())/s"
    }

    private var emptyState: some View {
        ContentUnavailableView {
            if model.fullDiskAccessLikelyGranted {
                Label("Aucune analyse", systemImage: "internaldrive")
            } else {
                Label("Accès au disque requis", systemImage: "lock.open")
            }
        } description: {
            if model.fullDiskAccessLikelyGranted {
                Text("Lance une première analyse manuelle. Elle servira de référence pour mesurer les prochaines variations.")
            } else {
                Text("Autorise Where The GBs? dans les réglages de confidentialité de macOS, puis rouvre l’application.")
            }
        } actions: {
            if model.fullDiskAccessLikelyGranted {
                Button("Analyser le disque") { model.startScan() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Ouvrir les réglages") { model.openFullDiskAccessSettings() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

struct OccupiedSpaceView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                if let scan = model.selectedScan, !model.fullDiskAccessLikelyGranted {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Autorisation requise avant de créer la référence")
                                .font(.subheadline.weight(.semibold))
                            Text("Ce relevé contient \(scan.errorCount.formatted()) accès refusés. Accorde l’accès complet au disque, rouvre l’app, puis relance l’analyse.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Ouvrir les réglages") {
                            model.openFullDiskAccessSettings()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.10))
                    Divider()
                } else if let scan = model.selectedScan, scan.errorCount > 0 {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Relève la référence une nouvelle fois")
                                .font(.subheadline.weight(.semibold))
                            Text("L’accès complet est actif, mais ce relevé avait encore \(scan.errorCount.formatted()) accès refusés. Relance l’analyse pour obtenir un résultat plus complet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Relancer l’analyse") {
                            model.startScan()
                        }
                        .disabled(model.isScanning)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.10))
                    Divider()
                } else if model.selectedScan != nil && model.compatibleComparisonScans.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Point de référence prêt")
                                .font(.subheadline.weight(.semibold))
                            Text("Déplie Users, puis ton dossier personnel : les éléments sont classés du plus lourd au plus léger. Après une nouvelle perte d’espace, relance la même analyse et ouvre Évolution.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.green.opacity(0.08))
                    Divider()
                }
                scanPicker
                Divider()
                List(model.rootEntries) { entry in
                    EntryDisclosureRow(entry: entry)
                }
                .listStyle(.inset)
                .frame(maxHeight: .infinity)
            }
            .frame(minWidth: 580)
            .frame(maxHeight: .infinity)

            InspectorView(entry: model.selectedEntry)
                .frame(minWidth: 280, idealWidth: 330, maxWidth: 420)
                .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanPicker: some View {
        VStack(spacing: 5) {
            HStack {
                Text("Relevé")
                    .foregroundStyle(.secondary)
                Picker("Relevé", selection: $model.selectedScanID) {
                    Text("Sélectionner").tag(UUID?.none)
                    ForEach(model.scans.filter { $0.status == .completed }) { scan in
                        Text(scan.startedAt.formatted(date: .abbreviated, time: .shortened))
                            .tag(Optional(scan.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 280)
                Spacer()
                Text("Taille sur le disque")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if let scan = model.selectedScan, scan.excludedCloudCount > 0 {
                    Label("\(scan.excludedCloudCount.formatted()) clouds exclus", systemImage: "cloud.slash")
                        .help("Ces fournisseurs sont visibles dans l’arborescence, mais leur contenu n’a pas été parcouru.")
                }
                Spacer()
                Text("Éléments de moins de 8 Mo regroupés")
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

struct EntryDisclosureRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry
    @State private var isExpanded = false
    @State private var children: [StorageEntry] = []
    @State private var isLoading = false

    var body: some View {
        if entry.isDirectory {
            DisclosureGroup(isExpanded: $isExpanded) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.leading, 28)
                } else {
                    ForEach(children) { child in
                        EntryDisclosureRow(entry: child)
                    }
                }
            } label: {
                EntryRow(entry: entry)
            }
            .onChange(of: isExpanded) { _, expanded in
                guard expanded, children.isEmpty else { return }
                Task { await loadChildren() }
            }
        } else {
            EntryRow(entry: entry)
        }
    }

    private func loadChildren() async {
        isLoading = true
        defer { isLoading = false }
        do {
            children = try await model.loadChildren(of: entry)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

struct EntryRow: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: entry.kind.symbolName)
                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 18)
            Text(entry.name.isEmpty ? entry.path : entry.name)
                .lineLimit(1)
            if entry.readError != nil && entry.kind != .excludedCloud {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(entry.readError ?? "Élément partiellement inaccessible")
            }
            Spacer()
            if let delta = entry.delta, delta != 0 {
                Text(ByteCount.signedString(delta))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(delta > 0 ? .orange : .green)
            }
            Text(ByteCount.string(entry.allocatedSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selectedEntry = entry }
        .contextMenu {
            if entry.kind != .aggregate {
                Button("Afficher dans le Finder") { model.reveal(entry.path) }
            }
        }
    }
}

struct InspectorView: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry?

    var body: some View {
        if let entry {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label(entry.name.isEmpty ? entry.path : entry.name, systemImage: entry.kind.symbolName)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)

                    detail("Taille sur le disque", ByteCount.string(entry.allocatedSize))
                    detail("Taille logique", ByteCount.string(entry.logicalSize))
                    if let delta = entry.delta {
                        detail("Évolution", ByteCount.signedString(delta))
                    }
                    if let date = entry.modificationDate {
                        detail("Modifié", date.formatted(date: .abbreviated, time: .shortened))
                    }

                    Divider()
                    Text("Emplacement")
                        .font(.headline)
                    Text(entry.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    if entry.kind == .aggregate {
                        Divider()
                        Text("Petits éléments regroupés")
                            .font(.headline)
                        Text("Cette ligne additionne les petits fichiers et dossiers directement contenus ici. Ils sont comptés dans la taille, mais ne sont pas enregistrés individuellement dans l’historique afin de garder les analyses rapides et compactes.")
                            .foregroundStyle(.secondary)
                    } else if entry.kind == .excludedCloud {
                        Divider()
                        Text("Stockage cloud non analysé")
                            .font(.headline)
                        Text("Ce fournisseur a été exclu selon les options de l’analyse. Son contenu n’a pas été parcouru afin qu’il ne ralentisse pas le relevé global.")
                            .foregroundStyle(.secondary)
                        Text("Tu peux l’inclure dans une prochaine analyse depuis le menu Clouds.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let explanation = KnownLocations.explanation(for: entry.path) {
                        Divider()
                        Text(explanation.title)
                            .font(.headline)
                        Text(explanation.purpose)
                        Text("En cas de suppression")
                            .font(.subheadline.weight(.semibold))
                        Text(explanation.deletionImpact)
                        Text(explanation.confidence)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Divider()
                        Text("Élément non documenté")
                            .font(.headline)
                        Text("Where The GBs? connaît sa taille et son emplacement, mais ne peut pas encore expliquer son rôle avec certitude.")
                            .foregroundStyle(.secondary)
                    }

                    if entry.kind != .aggregate {
                        Button("Afficher dans le Finder", systemImage: "folder") {
                            model.reveal(entry.path)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView(
                "Aucune sélection",
                systemImage: "sidebar.right",
                description: Text("Sélectionne un dossier ou un fichier pour afficher ses détails.")
            )
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
    }
}

struct EvolutionView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            comparisonPickers
            if let current = model.selectedScan, let previous = model.comparisonScan {
                HStack(spacing: 8) {
                    Image(systemName: "internaldrive")
                    Text("Variation de l’espace libre :")
                    Text(ByteCount.signedString(current.freeSpace - previous.freeSpace))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    Text("entre les deux relevés")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
            Divider()
            if model.comparisonScanID == nil {
                ContentUnavailableView(
                    "Point de référence prêt",
                    systemImage: "arrow.triangle.2.circlepath",
                    description: Text("Continue à utiliser ton Mac. Quand l’espace disponible change, relance une analyse avec la même sélection de clouds : les dossiers et fichiers qui ont grossi apparaîtront ici.")
                )
            } else if model.changes.isEmpty {
                ContentUnavailableView(
                    "Aucune variation mesurée",
                    systemImage: "equal.circle",
                    description: Text("Les éléments mesurés ont la même taille dans ces deux relevés.")
                )
            } else {
                List(model.changes) { change in
                    HStack(spacing: 10) {
                        Image(systemName: change.kind.symbolName)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(change.name).lineLimit(1)
                            Text(change.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(ByteCount.signedString(change.delta))
                            .font(.body.monospacedDigit().weight(.medium))
                            .foregroundStyle(change.delta > 0 ? .orange : .green)
                            .frame(width: 110, alignment: .trailing)
                    }
                    .contextMenu {
                        Button("Afficher dans le Finder") { model.reveal(change.path) }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var comparisonPickers: some View {
        HStack(spacing: 14) {
            Text("Comparer")
            Picker("Analyse récente", selection: $model.selectedScanID) {
                ForEach(model.scans.filter { $0.status == .completed }) { scan in
                    Text(scan.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .tag(Optional(scan.id))
                }
            }
            .labelsHidden()
            Text("avec")
                .foregroundStyle(.secondary)
            Picker("Analyse précédente", selection: $model.comparisonScanID) {
                Text("Choisir").tag(UUID?.none)
                ForEach(model.compatibleComparisonScans) { scan in
                    Text(scan.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .tag(Optional(scan.id))
                }
            }
            .labelsHidden()
            Spacer()
            Text("Les 500 variations les plus importantes")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct HistoryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsDeleteConfirmation = false

    var body: some View {
        List(model.scans, selection: $model.selectedScanID) { scan in
            HStack(spacing: 12) {
                Image(systemName: statusSymbol(scan.status))
                    .foregroundStyle(statusColor(scan.status))
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(scan.startedAt.formatted(date: .complete, time: .shortened))
                    Text(historyDetail(for: scan))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(ByteCount.string(scan.freeSpace) + " libres")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .tag(scan.id)
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Les relevés stockent uniquement les chemins, tailles et dates.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Supprimer le relevé", role: .destructive) {
                    showsDeleteConfirmation = true
                }
                .disabled(model.selectedScanID == nil || model.isScanning)
            }
            .padding(12)
            .background(.bar)
        }
        .confirmationDialog(
            "Supprimer ce relevé ?",
            isPresented: $showsDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Supprimer définitivement", role: .destructive) {
                Task { await model.deleteSelectedScan() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les chemins, tailles et dates de ce relevé seront supprimés de l’historique. Les fichiers du Mac ne seront pas modifiés.")
        }
    }

    private func historyDetail(for scan: ScanRecord) -> String {
        var parts = [
            "\(scan.itemCount.formatted()) éléments",
            "\(scan.errorCount.formatted()) erreurs de lecture"
        ]
        if scan.excludedCloudCount > 0 {
            parts.append("\(scan.excludedCloudCount.formatted()) clouds exclus")
        }
        parts.append(scan.scopeDescription)
        return parts.joined(separator: " · ")
    }

    private func statusSymbol(_ status: ScanRecord.Status) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .running: "clock.fill"
        case .cancelled: "xmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private func statusColor(_ status: ScanRecord.Status) -> Color {
        switch status {
        case .completed: .green
        case .running: .blue
        case .cancelled: .secondary
        case .failed: .red
        }
    }
}
