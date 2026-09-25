import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Détails").font(.headline)
                Spacer()
                if entry != nil {
                    Button { model.selectedEntry = nil } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Effacer la sélection")
                    .help("Effacer la sélection")
                }
            }
            .padding(StorageStyle.pageInset)
            Divider()
            if let entry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 10) {
                            Image(systemName: entry.kind.symbolName)
                                .font(.system(size: 28, weight: .regular))
                                .foregroundStyle(entry.isDirectory ? Color.accentColor : .secondary)
                                .accessibilityHidden(true)
                            Text(entry.name.isEmpty ? entry.path : entry.name)
                                .font(.title3.weight(.semibold))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(entry.isRemoved ? StorageStyle.size(entry.previousAllocatedSize ?? 0) : StorageStyle.size(of: entry))
                                .font(.system(size: 25, weight: .semibold)).monospacedDigit()
                                .textSelection(.enabled)
                            Text(sizeCaption(for: entry))
                                .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if entry.isMeasured && !entry.isRemoved {
                            VStack(spacing: 10) {
                                detail("Taille logique", StorageStyle.size(entry.logicalSize))
                                if entry.sharedSize > 0 {
                                    detail("Partagé avec un clone", StorageStyle.size(entry.sharedSize))
                                        .help("Copie APFS, par exemple avec Dupliquer dans le Finder : ces blocs appartiennent aussi à un autre fichier et n’occupent le disque qu’une fois.")
                                }
                                if let delta = entry.delta {
                                    HStack {
                                        Text("Évolution").foregroundStyle(StorageStyle.secondaryText)
                                        Spacer()
                                        DeltaLabel(bytes: delta)
                                    }
                                    .font(.callout)
                                    if let reference = model.comparisonScan {
                                        Text("Depuis le \(reference.startedAt.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                if let date = entry.modificationDate {
                                    detail("Modifié le", date.formatted(date: .abbreviated, time: .shortened))
                                }
                            }
                            .help("La taille sur le disque correspond à l’espace alloué. La taille logique correspond à la longueur des fichiers.")
                        }
                        if let readError = entry.readError, entry.kind != .excludedCloud {
                            Label(readError, systemImage: "exclamationmark.shield")
                                .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Emplacement").font(.headline)
                            Text(entry.path)
                                .font(.callout.monospaced()).foregroundStyle(StorageStyle.secondaryText)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if entry.canReveal {
                                Button("Afficher dans le Finder", systemImage: "folder") { model.reveal(entry.path) }
                                    .padding(.top, 4)
                            }
                        }
                        Divider()
                        explanation(for: entry)
                    }
                    .padding(StorageStyle.pageInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ContentUnavailableView {
                    Label("Tout commence par un dossier", systemImage: "cursorarrow.click")
                } description: {
                    Text("Sélectionne un élément pour voir sa taille, son emplacement et son rôle lorsqu’il est connu.")
                }
                .frame(maxHeight: .infinity)
            }
        }
        .background(StorageStyle.chrome)
    }

    @ViewBuilder
    private func explanation(for entry: StorageEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if entry.kind == .aggregate, let parent = entry.parentPath, PrivacyRules.isPrivateRoot(parent) {
                Text(PrivacyRules.explanation.title).font(.headline)
                Text(PrivacyRules.explanation.deletionImpact)
                    .foregroundStyle(StorageStyle.secondaryText)
            } else if entry.kind == .aggregate {
                Text("Petits éléments regroupés").font(.headline)
                Text("Cette ligne additionne les petits fichiers et dossiers directement contenus ici. Ils sont comptés dans la taille, mais ne sont pas enregistrés individuellement dans l’historique afin de garder les analyses rapides et compactes.")
                    .foregroundStyle(StorageStyle.secondaryText)
            } else if entry.kind == .excludedCloud {
                Text("Stockage cloud non analysé").font(.headline)
                Text("Ce fournisseur a été exclu selon les options du relevé. Son contenu n’a pas été parcouru et sa taille n’a pas été mesurée.")
                    .foregroundStyle(StorageStyle.secondaryText)
                Text("Tu peux l’inclure dans une prochaine analyse depuis le menu Clouds.")
                    .foregroundStyle(StorageStyle.secondaryText)
            } else if let explanation = KnownLocations.explanation(for: entry.path) {
                Text(explanation.title).font(.headline)
                Text(explanation.purpose)
                Text("En cas de suppression").font(.subheadline.weight(.semibold)).padding(.top, 6)
                Text(explanation.deletionImpact).foregroundStyle(StorageStyle.secondaryText)
                Text(explanation.confidence).font(.caption).foregroundStyle(StorageStyle.secondaryText)
            } else {
                Text("Rôle non documenté").font(.headline)
                Text("Where The GBs? connaît sa taille et son emplacement, mais ne peut pas encore expliquer son rôle avec certitude.")
                    .foregroundStyle(StorageStyle.secondaryText)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sizeCaption(for entry: StorageEntry) -> String {
        if !entry.isMeasured { return "Contenu exclu de cette analyse" }
        if entry.isRemoved {
            return "Dans le relevé de référence. Absent de celui-ci : supprimé, déplacé ou devenu trop petit pour être enregistré."
        }
        return "Sur le disque"
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(StorageStyle.secondaryText)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
    }
}
