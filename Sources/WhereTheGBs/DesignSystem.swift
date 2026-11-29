import SwiftUI

/// Shared macOS presentation rules. System colors follow appearance and contrast settings.
enum StorageStyle {
    static let pageInset: CGFloat = 20
    static let inspectorWidth: CGFloat = 310
    static let canvas = Color(nsColor: .textBackgroundColor)
    static let chrome = Color(nsColor: .windowBackgroundColor)
    static let secondaryText = adaptive(light: NSColor(white: 0.40, alpha: 1), dark: NSColor(white: 0.70, alpha: 1))
    static let growth = adaptive(light: NSColor(red: 0.58, green: 0.23, blue: 0, alpha: 1), dark: .systemOrange)
    static let decrease = adaptive(light: NSColor(red: 0.14, green: 0.43, blue: 0.21, alpha: 1), dark: .systemGreen)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static func size(_ bytes: Int64) -> String {
        ByteCount.string(bytes)
    }

    /// Excluded clouds are stored with a size of zero: they were not measured.
    static func size(of entry: StorageEntry) -> String {
        if !entry.isMeasured { return String(localized: "Not measured") }
        if entry.isRemoved { return "—" }
        return ByteCount.string(entry.allocatedSize)
    }

    /// Size in the other scan of an item recorded in only one of them.
    static func belowThreshold(_ threshold: Int64) -> String {
        threshold > 0 ? "< \(ByteCount.string(threshold))" : "—"
    }

    static func fraction(_ bytes: Int64, of total: Int64) -> Double {
        guard bytes > 0, total > 0 else { return 0 }
        return min(1, Double(bytes) / Double(total))
    }
}

struct SizeBar: View {
    let fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint)
                    .frame(width: geometry.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct DeltaLabel: View {
    let bytes: Int64
    var isSelected = false
    var body: some View {
        Label(ByteCount.signedString(bytes), systemImage: bytes > 0 ? "arrow.up.right" : bytes < 0 ? "arrow.down.right" : "equal")
            .monospacedDigit()
            .foregroundStyle(isSelected ? Color.primary : bytes > 0 ? StorageStyle.growth : bytes < 0 ? StorageStyle.decrease : StorageStyle.secondaryText)
            .accessibilityLabel(bytes > 0 ? String(localized: "Increase of \(ByteCount.string(bytes))") : bytes < 0 ? String(localized: "Decrease of \(ByteCount.string(-bytes))") : String(localized: "No change"))
    }
}

struct GuidanceView: View {
    let title: String
    let message: String
    let symbol: String
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).font(.body)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(message).font(.callout).foregroundStyle(StorageStyle.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(StorageStyle.pageInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StorageStyle.chrome)
    }
}

struct ScanPicker: View {
    let title: String
    let scans: [ScanRecord]
    @Binding var selection: UUID?
    var placeholder = String(localized: "Choose a snapshot")

    var body: some View {
        Picker(title, selection: $selection) {
            Text(placeholder).tag(UUID?.none)
            ForEach(scans) { scan in
                Text(scan.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .tag(Optional(scan.id))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
