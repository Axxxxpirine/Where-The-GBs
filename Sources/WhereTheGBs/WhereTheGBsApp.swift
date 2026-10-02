import SwiftUI

@main
struct WhereTheGBsApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        // One window: every view shares the same scan, selection and analysis.
        Window("Where The GBs?", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Analyser le disque") {
                    model.startScan()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(model.isScanning || model.isExporting)
                Button("Exporter le relevé et sa référence…") { model.exportScans() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.canExport)
            }
        }
    }
}
