import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var model: AppModel
    let entry: StorageEntry?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Details").font(.headline)
                Spacer()
                if entry != nil {
                    Button { model.selectedEntry = nil } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear Selection")
                    .help("Clear Selection")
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
                                detail("Logical size", StorageStyle.size(entry.logicalSize))
                                if entry.sharedSize > 0 {
                                    detail("Shared with a clone", StorageStyle.size(entry.sharedSize))
                                        .help("APFS copy, for example made with Duplicate in the Finder: these blocks also belong to another file and use disk space only once.")
                                }
                                if let delta = entry.delta {
                                    HStack {
                                        Text("Change").foregroundStyle(StorageStyle.secondaryText)
                                        Spacer()
                                        DeltaLabel(bytes: delta)
                                    }
                                    .font(.callout)
                                    if let reference = model.comparisonScan {
                                        Text("Since \(reference.startedAt.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(StorageStyle.secondaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                if let date = entry.modificationDate {
                                    detail("Modified", date.formatted(date: .abbreviated, time: .shortened))
                                }
                            }
                            .help("Size on disk is the allocated space. Logical size is the length of the files.")
                        }
                        if let readError = entry.readError, entry.kind != .excludedCloud {
                            Label(readError, systemImage: "exclamationmark.shield")
                                .font(.callout).foregroundStyle(StorageStyle.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Location").font(.headline)
                            Text(entry.path)
                                .font(.callout.monospaced()).foregroundStyle(StorageStyle.secondaryText)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if entry.canReveal {
                                Button("Show in Finder", systemImage: "folder") { model.reveal(entry.path) }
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
                    Label("Start with a folder", systemImage: "cursorarrow.click")
                } description: {
                    Text("Select an item to see its size, its location and, when known, its role.")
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
                Text("Grouped small items").font(.headline)
                Text("This row adds up the small files and folders directly inside this folder. They count toward the size, but are not recorded individually in the history, to keep scans fast and compact.")
                    .foregroundStyle(StorageStyle.secondaryText)
            } else if entry.kind == .excludedCloud {
                Text("Cloud storage not scanned").font(.headline)
                Text("This provider was excluded by the scan options. Its contents were not browsed and its size was not measured.")
                    .foregroundStyle(StorageStyle.secondaryText)
                Text("You can include it in a later scan from the Clouds menu.")
                    .foregroundStyle(StorageStyle.secondaryText)
            } else if let explanation = KnownLocations.explanation(for: entry.path) {
                Text(explanation.title).font(.headline)
                Text(explanation.purpose)
                Text("If deleted").font(.subheadline.weight(.semibold)).padding(.top, 6)
                Text(explanation.deletionImpact).foregroundStyle(StorageStyle.secondaryText)
                Text(explanation.confidence).font(.caption).foregroundStyle(StorageStyle.secondaryText)
            } else {
                Text("Role not documented").font(.headline)
                Text("Where The GBs? knows its size and location, but cannot yet explain its role with certainty.")
                    .foregroundStyle(StorageStyle.secondaryText)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sizeCaption(for entry: StorageEntry) -> String {
        if !entry.isMeasured { return String(localized: "Content excluded from this scan") }
        if entry.isRemoved {
            return String(localized: "In the reference snapshot. Missing from this one: deleted, moved or now too small to be recorded.")
        }
        return String(localized: "On disk")
    }

    private func detail(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(StorageStyle.secondaryText)
            Spacer(minLength: 0)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
    }
}
