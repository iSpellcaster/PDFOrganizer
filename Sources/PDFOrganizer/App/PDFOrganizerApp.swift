import AppKit
import SwiftUI

@main
struct PDFOrganizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("PDF Organizer", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 560)
        }
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when started with `swift run` (no app bundle).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Library…") { model.activeSheet = .newLibrary }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Smart View…") { model.activeSheet = .newSmartView(prefill: []) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(model.db == nil)
        }

        CommandMenu("Document") {
            Button("Open in Viewer") { model.open(model.selectedDocuments) }
                .keyboardShortcut("o")
                .disabled(model.selection.isEmpty)
            Button("Quick Look") { model.showQuickLook(model.selectedDocuments) }
                .keyboardShortcut("y")
                .disabled(model.selection.isEmpty)
            Button("Show in Finder") { model.reveal(model.selectedDocuments) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selection.isEmpty)
            Button("Rename…") {
                if let doc = model.selectedDocuments.first { model.activeSheet = .renameFile(doc.id) }
            }
            .disabled(model.selection.count != 1)

            Divider()

            Button("Edit Tags…") { model.activeSheet = .tagEditor }
                .keyboardShortcut("t")
                .disabled(model.selection.isEmpty)
            Menu("Rating") {
                ForEach(0...5, id: \.self) { rating in
                    Button(rating == 0 ? "No Rating" : String(repeating: "★", count: rating)) {
                        model.setRating(rating, for: model.selectedDocuments)
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(rating))), modifiers: .command)
                }
            }
            .disabled(model.selection.isEmpty)
            Button("Choose Cover Page…") {
                if let doc = model.selectedDocuments.first { model.activeSheet = .coverPicker(doc.id) }
            }
            .disabled(model.selection.count != 1)

            Divider()

            // ⌘⌫ is handled by the key monitor so it never interferes with text fields.
            Button("Move to Trash… (⌘⌫)") { model.requestTrash(model.selectedDocuments) }
                .disabled(model.selection.isEmpty)

            Divider()

            Button("Select All PDFs") { model.selectAll() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Rescan Library") { model.rescan() }
                .keyboardShortcut("r")
                .disabled(model.db == nil)
        }
    }
}
