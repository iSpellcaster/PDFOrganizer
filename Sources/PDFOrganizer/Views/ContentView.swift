import AppKit
import QuickLook
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if model.libraries.isEmpty {
                WelcomeView()
            } else {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
                } content: {
                    LibraryGridView()
                        .navigationSplitViewColumnWidth(min: 380, ideal: 720)
                } detail: {
                    InspectorView()
                        .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 420)
                }
                .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search titles, tags, full text")
            }
        }
        .background(WindowAccessor { model.mainWindow = $0 })
        .onAppear { model.installKeyMonitor() }
        .sheet(item: $model.activeSheet) { sheet in
            sheetContent(sheet).environmentObject(model)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .quickLookPreview($model.quickLookURL, in: model.quickLookItems)
        .confirmationDialog(
            trashTitle,
            isPresented: Binding(
                get: { model.pendingTrash != nil },
                set: { if !$0 { model.pendingTrash = nil } }
            ),
            presenting: model.pendingTrash
        ) { docs in
            Button("Move to Trash", role: .destructive) { model.trash(docs) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You can put them back from the Trash in Finder. Their tags, rating and cover choice return with them.")
        }
    }

    private var trashTitle: String {
        guard let docs = model.pendingTrash else { return "" }
        if docs.count == 1, let doc = docs.first { return "Move “\(doc.displayTitle)” to the Trash?" }
        return "Move \(docs.count) PDFs to the Trash?"
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .newLibrary:
            LibraryEditor(library: Library(name: "", folders: []), isNew: true)
        case .editLibrary(let id):
            if let library = model.libraries.first(where: { $0.id == id }) {
                LibraryEditor(library: library, isNew: false)
            }
        case .newSmartView(let tags):
            SmartViewEditor(smartView: SmartView(id: 0, name: "", requiredTags: tags))
        case .editSmartView(let id):
            if let view = model.smartViews.first(where: { $0.id == id }) {
                SmartViewEditor(smartView: view)
            }
        case .tagEditor:
            TagEditorSheet()
        case .coverPicker(let id):
            if let doc = model.document(id) {
                CoverPickerSheet(doc: doc)
            }
        case .renameTag(let tag):
            RenameTagSheet(oldName: tag)
        case .newTag:
            NewTagSheet()
        case .renameFile(let id):
            if let doc = model.document(id) {
                RenameFileSheet(doc: doc)
            }
        case .editInfo(let id):
            if let doc = model.document(id) {
                EditInfoSheet(doc: doc)
            }
        }
    }
}

/// Gives the model a reference to the main window (for keyboard handling).
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("Welcome to PDF Organizer")
                .font(.title)
            Text("Create a library and add the folders that contain your PDFs.")
                .foregroundStyle(.secondary)
            Button("Create Library…") { model.activeSheet = .newLibrary }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
