import AppKit
import PDFKit
import SwiftUI

// MARK: - Library editor

struct LibraryEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var library: Library
    let isNew: Bool
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Library" : "Edit Library").font(.headline)

            TextField("Name", text: $library.name)
                .textFieldStyle(.roundedBorder)

            Text("Managed folders (scanned including subfolders)")
                .font(.subheadline)
            List {
                if library.folders.isEmpty {
                    Text("No folders yet").foregroundStyle(.secondary)
                }
                ForEach(library.folders, id: \.self) { folder in
                    HStack {
                        Image(systemName: "folder")
                        Text(folder).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            library.folders.removeAll { $0 == folder }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove folder from library (files are not touched)")
                    }
                }
            }
            .frame(height: 150)
            Button("Add Folders…", action: addFolders)

            Divider()

            Toggle("Create tags from subfolder names", isOn: $library.tagFromSubfolders)
            if library.tagFromSubfolders {
                Picker("Subfolder levels", selection: $library.subfolderTagDepth) {
                    Text("All levels").tag(0)
                    Text("First level only").tag(1)
                    Text("First 2 levels").tag(2)
                    Text("First 3 levels").tag(3)
                }
                .frame(maxWidth: 300)
                Text("Example: in a managed folder “Studies”, the file Studies/Math/Linear Algebra/paper.pdf gets the tags “Math” and “Linear Algebra”. New PDFs are tagged when they're found; PDFs already in the library are tagged when you save this. Tags are only added, never removed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Picker("Open PDFs with", selection: viewerBinding) {
                Text("App default (Settings)").tag("")
                Divider()
                ForEach(ViewerService.pdfApps(), id: \.path) { app in
                    Text(ViewerService.name(of: app)).tag(app.path)
                }
            }

            HStack {
                if !isNew {
                    Button("Delete Library…", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") {
                    model.saveLibrary(library)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(library.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500)
        .confirmationDialog("Delete the library “\(library.name)”?", isPresented: $confirmDelete) {
            Button("Delete Library", role: .destructive) {
                model.deleteLibrary(library.id)
                dismiss()
            }
        } message: {
            Text("Your PDF files and their Finder tags are not touched. Ratings, cover choices and smart views of this library are removed.")
        }
    }

    private var viewerBinding: Binding<String> {
        Binding(
            get: { library.viewerAppPath ?? "" },
            set: { library.viewerAppPath = $0.isEmpty ? nil : $0 }
        )
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.standardizedFileURL.path
            if !library.folders.contains(path) { library.folders.append(path) }
        }
        if library.name.trimmingCharacters(in: .whitespaces).isEmpty, let first = panel.urls.first {
            library.name = first.lastPathComponent
        }
    }
}

// MARK: - Smart view editor

struct SmartViewEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var smartView: SmartView
    @State private var filter = ""

    private var filteredTags: [String] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        return model.allTagNames.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(smartView.id == 0 ? "New Smart View" : "Edit Smart View").font(.headline)

            TextField("Name (optional)", text: $smartView.name)
                .textFieldStyle(.roundedBorder)

            Text("Shows PDFs that have **all** selected tags, grouped by their other tags.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !smartView.requiredTags.isEmpty {
                FlowLayout(spacing: 5) {
                    ForEach(smartView.requiredTags, id: \.self) { tag in
                        TagChip(name: tag, onRemove: { smartView.requiredTags.removeAll { $0 == tag } })
                    }
                }
            }

            TextField("Filter tags", text: $filter)
                .textFieldStyle(.roundedBorder)
            List {
                ForEach(filteredTags, id: \.self) { tag in
                    Toggle(tag, isOn: binding(for: tag))
                        .toggleStyle(.checkbox)
                }
            }
            .frame(height: 220)

            HStack {
                Text("Matches \(model.matchCount(for: smartView.requiredTags)) PDFs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.saveSmartView(smartView)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(smartView.requiredTags.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func binding(for tag: String) -> Binding<Bool> {
        Binding(
            get: { smartView.requiredTags.contains(tag) },
            set: { isOn in
                if isOn {
                    if !smartView.requiredTags.contains(tag) { smartView.requiredTags.append(tag) }
                } else {
                    smartView.requiredTags.removeAll { $0 == tag }
                }
            }
        )
    }
}

// MARK: - Cover picker

/// Renders page thumbnails of one PDF for choosing its cover.
final class PageRenderer: ObservableObject, @unchecked Sendable {
    let pageCount: Int
    private let document: PDFDocument?
    private let queue = DispatchQueue(label: "PageRenderer", qos: .userInitiated)

    init(url: URL) {
        document = PDFDocument(url: url)
        pageCount = document?.pageCount ?? 0
    }

    func image(at index: Int) async -> RenderedImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let page = self.document?.page(at: index) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: RenderedImage(image: CoverCache.renderThumbnail(page: page, width: 240)))
            }
        }
    }
}

struct CoverPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let doc: Document
    @StateObject private var renderer: PageRenderer

    init(doc: Document) {
        self.doc = doc
        _renderer = StateObject(wrappedValue: PageRenderer(url: doc.url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose Cover Page").font(.headline)
            Text(doc.displayTitle).foregroundStyle(.secondary).lineLimit(1)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 12)], spacing: 14) {
                    ForEach(0..<renderer.pageCount, id: \.self) { index in
                        PageThumbnail(renderer: renderer, index: index, isCurrent: index == doc.coverPage)
                            .onTapGesture {
                                model.setCoverPage(index, for: doc)
                                dismiss()
                            }
                    }
                }
                .padding(4)
            }
            .frame(width: 640, height: 480)

            HStack {
                Text("Click a page to use it as the cover.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }
}

private struct PageThumbnail: View {
    let renderer: PageRenderer
    let index: Int
    let isCurrent: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Rectangle().fill(Color.secondary.opacity(0.1))
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 110, height: 150)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(isCurrent ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isCurrent ? 3 : 1)
            )
            Text(isCurrent ? "Page \(index + 1) · cover" : "Page \(index + 1)")
                .font(.caption)
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
        }
        .contentShape(Rectangle())
        .task { image = await renderer.image(at: index)?.image }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage("defaultViewerPath") private var viewerPath = ""
    @State private var cacheCleared = false

    var body: some View {
        Form {
            Picker("Open PDFs with", selection: $viewerPath) {
                Text("System default (\(ViewerService.systemDefaultApp().map(ViewerService.name(of:)) ?? "Preview"))").tag("")
                Divider()
                ForEach(ViewerService.pdfApps(), id: \.path) { app in
                    Text(ViewerService.name(of: app)).tag(app.path)
                }
            }
            Text("Each library can override this in Edit Library.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            HStack {
                Button("Clear Cover Cache") {
                    CoverCache.shared.clear()
                    cacheCleared = true
                }
                if cacheCleared {
                    Text("Cleared").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
