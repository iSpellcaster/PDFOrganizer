import SwiftUI

struct LibraryGridView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("coverWidth") private var coverWidth: Double = 140
    @State private var isDropTargeted = false
    @State private var dropCandidates: [URL] = []

    private var showsDropHint: Bool { isDropTargeted && !dropCandidates.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if model.documents.isEmpty {
                    emptyState
                } else {
                    grid
                }
                if showsDropHint {
                    DropBanner(
                        count: dropCandidates.count,
                        folder: model.dropDestinationFolder.map { model.libraryRelativeName(of: $0) },
                        tags: model.dropTags
                    )
                    .padding(16)
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if showsDropHint {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                model.importDroppedFiles(urls)
            } isTargeted: { targeted in
                isDropTargeted = targeted
                dropCandidates = targeted ? model.newPDFsInCurrentDrag() : []
            }
            Divider()
            StatusBar()
        }
        .navigationTitle(model.title)
        .navigationSubtitle(model.currentLibrary?.name ?? "")
        .toolbar { toolbarContent }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: coverWidth + 12, maximum: coverWidth + 48), spacing: 16, alignment: .top)]
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20, pinnedViews: [.sectionHeaders]) {
                if model.groups.isEmpty {
                    ForEach(model.documents) { doc in cell(doc) }
                } else {
                    ForEach(model.groups) { group in
                        Section {
                            if !model.collapsedGroups.contains(group.id) {
                                ForEach(group.documents) { doc in cell(doc) }
                            }
                        } header: {
                            GroupHeader(group: group, isCollapsed: model.collapsedGroups.contains(group.id)) {
                                model.toggleGroup(group.id)
                            }
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { model.selection = [] }
        }
    }

    private func cell(_ doc: Document) -> some View {
        DocumentCell(
            doc: doc,
            isSelected: model.selection.contains(doc.id),
            coverWidth: coverWidth,
            showSnippet: !model.searchText.isEmpty
        )
        .onTapGesture(count: 2) { model.open([doc]) }
        .onTapGesture { model.click(doc.id) }
        .draggable(doc.url)
        .contextMenu { DocumentContextMenu(doc: doc) }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 12) {
            if model.currentLibrary?.folders.isEmpty ?? true {
                Image(systemName: "folder.badge.plus").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("This library has no folders yet.").font(.title3)
                Button("Add Folders…") {
                    if let id = model.currentLibraryID { model.activeSheet = .editLibrary(id) }
                }
            } else if model.scanStatus != nil && model.totalCount == 0 {
                ProgressView()
                Text("Scanning your folders…").foregroundStyle(.secondary)
            } else {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("No PDFs match.").font(.title3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            LibraryMenu()
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Slider(value: $coverWidth, in: 90...260) { Text("Cover Size") }
                .frame(width: 110)
                .help("Cover size")
            Menu {
                Picker("Sort By", selection: $model.sort) {
                    ForEach(DocumentSort.allCases) { sort in Text(sort.label).tag(sort) }
                }
                .pickerStyle(.inline)
                Picker("Minimum Rating", selection: $model.minRating) {
                    Text("Any Rating").tag(0)
                    ForEach(1...5, id: \.self) { rating in
                        Text(String(repeating: "★", count: rating) + (rating < 5 ? " or more" : "")).tag(rating)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sort & Filter", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help("Sort & filter")
            Button {
                model.activeSheet = .tagEditor
            } label: {
                Label("Edit Tags", systemImage: "tag")
            }
            .disabled(model.selection.isEmpty)
            .help("Edit tags of the selected PDFs (T)")
            Button {
                model.rescan()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .help("Rescan library folders (⌘R)")
        }
    }
}

struct LibraryMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Menu {
            ForEach(model.libraries) { library in
                Button {
                    model.currentLibraryID = library.id
                } label: {
                    if library.id == model.currentLibraryID {
                        Label(library.name, systemImage: "checkmark")
                    } else {
                        Text(library.name)
                    }
                }
            }
            Divider()
            Button("New Library…") { model.activeSheet = .newLibrary }
            Button("Edit Library…") {
                if let id = model.currentLibraryID { model.activeSheet = .editLibrary(id) }
            }
            .disabled(model.currentLibraryID == nil)
        } label: {
            Label(model.currentLibrary?.name ?? "Library", systemImage: "books.vertical")
                .labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help("Switch library")
    }
}

/// Shown while PDFs from Finder hover over the grid.
struct DropBanner: View {
    let count: Int
    let folder: String?
    let tags: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(count == 1 ? "Add 1 PDF to this library" : "Add \(count) PDFs to this library",
                  systemImage: "tray.and.arrow.down")
                .font(.headline)
            if let folder {
                Text("Moves to: \(folder)")
            } else {
                Text("This library has no folder yet").foregroundStyle(.red)
            }
            Text(tags.isEmpty ? "No shared tags to add" : "Tags: " + tags.joined(separator: ", "))
            Text("Hold ⌥ while dropping to copy instead of move.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
    }
}

struct GroupHeader: View {
    let group: DocumentGroup
    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Image(systemName: group.isOther ? "tray" : "tag")
            Text(group.name).font(.headline)
            Text("\(group.documents.count)").font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
    }
}

struct StatusBar: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Text(summary).font(.caption).foregroundStyle(.secondary)
            Spacer()
            if let status = model.scanStatus {
                ProgressView().controlSize(.small)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private var summary: String {
        let count = model.documents.count
        var text = "\(count) PDF" + (count == 1 ? "" : "s")
        if !model.groups.isEmpty { text += " in \(model.groups.count) groups" }
        if !model.selection.isEmpty { text += " · \(model.selection.count) selected" }
        return text
    }
}

struct DocumentContextMenu: View {
    @EnvironmentObject private var model: AppModel
    let doc: Document

    var body: some View {
        Button("Open") { model.open(model.targets(for: doc)) }
        Menu("Open With") {
            ForEach(ViewerService.pdfApps(), id: \.self) { app in
                Button(ViewerService.name(of: app)) { model.open(model.targets(for: doc), with: app.path) }
            }
        }
        Button("Quick Look") { model.showQuickLook(model.targets(for: doc)) }
        Button("Show in Finder") { model.reveal(model.targets(for: doc)) }
        Divider()
        Button("Edit Tags…") {
            _ = model.targets(for: doc)
            model.activeSheet = .tagEditor
        }
        Menu("Rating") {
            ForEach(0...5, id: \.self) { rating in
                Button(rating == 0 ? "No Rating" : String(repeating: "★", count: rating)) {
                    model.setRating(rating, for: model.targets(for: doc))
                }
            }
        }
        Button("Choose Cover Page…") { model.activeSheet = .coverPicker(doc.id) }
        Divider()
        Button("Copy Path") { model.copyPaths(model.targets(for: doc)) }
        Divider()
        Button("Move to Trash…", role: .destructive) { model.requestTrash(model.targets(for: doc)) }
    }
}
