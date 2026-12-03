import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: $model.sidebarSelection) {
            Section("Library") {
                Label("All PDFs", systemImage: "books.vertical")
                    .badge(model.totalCount)
                    .tag(SidebarItem.all)
                Label("Untagged", systemImage: "tag.slash")
                    .badge(model.untaggedCount)
                    .tag(SidebarItem.untagged)
            }

            Section {
                if model.smartViews.isEmpty {
                    Text("Combine tags into a view with +")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.smartViews) { view in
                    Label(view.name, systemImage: "rectangle.stack")
                        .help(view.requiredTags.joined(separator: " + "))
                        .contextMenu {
                            Button("Edit Smart View…") { model.activeSheet = .editSmartView(view.id) }
                            Button("Delete Smart View", role: .destructive) { model.deleteSmartView(view.id) }
                        }
                        .tag(SidebarItem.smartView(view.id))
                }
            } header: {
                HStack {
                    Text("Smart Views")
                    Spacer()
                    Button {
                        model.activeSheet = .newSmartView(prefill: [])
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New Smart View")
                }
            }

            Section {
                if model.tagCounts.isEmpty {
                    Text("Create tags with +, or select PDFs and press T")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.tagCounts) { tag in
                    Label(tag.name, systemImage: "tag")
                        .badge(tag.count)
                        .dropDestination(for: URL.self) { urls, _ in
                            model.handleDrop(urls, onTag: tag.name)
                        }
                        .contextMenu {
                            Button("New Smart View with “\(tag.name)”…") {
                                model.activeSheet = .newSmartView(prefill: [tag.name])
                            }
                            Button("Rename Tag…") { model.activeSheet = .renameTag(tag.name) }
                            Divider()
                            Button(tag.count == 0 ? "Delete Tag" : "Delete Tag…", role: .destructive) {
                                model.requestTagDeletion(tag)
                            }
                        }
                        .tag(SidebarItem.tag(tag.name))
                }
            } header: {
                HStack {
                    Text("Tags")
                    Spacer()
                    Button {
                        model.activeSheet = .newTag
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New Tag")
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                LibraryMenu()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                Divider()
            }
        }
        .confirmationDialog(
            "Delete the tag “\(model.pendingTagDeletion?.name ?? "")”?",
            isPresented: Binding(
                get: { model.pendingTagDeletion != nil },
                set: { if !$0 { model.pendingTagDeletion = nil } }
            ),
            presenting: model.pendingTagDeletion
        ) { tag in
            Button("Delete Tag", role: .destructive) { model.deleteTag(tag.name) }
            Button("Cancel", role: .cancel) {}
        } message: { tag in
            Text("The tag is removed from \(tag.count) PDF\(tag.count == 1 ? "" : "s") (also in Finder) and from any smart views that use it. The PDFs themselves are not deleted.")
        }
    }
}

/// Library switcher at the top of the sidebar.
struct LibraryMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Picker("Library", selection: $model.currentLibraryID) {
                ForEach(model.libraries) { library in
                    Text(library.name).tag(Optional(library.id))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity)
            .help("Switch library")

            Menu {
                Button("New Library…") { model.activeSheet = .newLibrary }
                Button("Edit Library…") {
                    if let id = model.currentLibraryID { model.activeSheet = .editLibrary(id) }
                }
                .disabled(model.currentLibraryID == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New or edit library")
        }
    }
}

/// Sidebar "+" in the Tags header.
struct NewTagSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var applyToSelection = true

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var alreadyExists: Bool {
        model.allTagNames.contains { $0.caseInsensitiveCompare(trimmedName) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Tag").font(.headline)
            TextField("Tag name", text: $name)
                .textFieldStyle(.roundedBorder)
            if alreadyExists {
                Text("This tag already exists.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !model.selection.isEmpty {
                Toggle("Add to the \(model.selection.count) selected PDF\(model.selection.count == 1 ? "" : "s")",
                       isOn: $applyToSelection)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(alreadyExists && (model.selection.isEmpty || !applyToSelection) ? "OK" : "Create") {
                    let docs = applyToSelection ? model.selectedDocuments : []
                    model.createTag(trimmedName, addTo: docs)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
