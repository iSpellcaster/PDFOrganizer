import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let docs = model.selectedDocuments
        Group {
            if docs.isEmpty {
                Text("No Selection")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if docs.count == 1, let doc = docs.first {
                SingleDocumentInspector(doc: doc)
                    .id(doc.id) // fresh state (e.g. the file-name field) for each PDF
            } else {
                MultiDocumentInspector(docs: docs)
            }
        }
    }
}

private func inspectorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
        content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
}

struct SingleDocumentInspector: View {
    @EnvironmentObject private var model: AppModel
    let doc: Document

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                CoverImage(doc: doc)
                    .frame(maxWidth: .infinity, maxHeight: 300)
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                    .onTapGesture(count: 2) { model.open([doc]) }

                HStack {
                    Button("Change Cover…") { model.activeSheet = .coverPicker(doc.id) }
                    if doc.coverPage > 0 {
                        Button("Use First Page") { model.setCoverPage(0, for: doc) }
                    }
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    Text(doc.displayTitle)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                    if let author = doc.author {
                        Text(author).foregroundStyle(.secondary)
                    }
                    Text("\(doc.pageCount) pages · \(ByteCountFormatter.string(fromByteCount: doc.fileSize, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                inspectorSection("Rating") {
                    RatingControl(rating: doc.rating, size: 17) { model.setRating($0, for: [doc]) }
                }

                inspectorSection("Tags") {
                    if !doc.tags.isEmpty {
                        FlowLayout(spacing: 5) {
                            ForEach(doc.tags, id: \.self) { tag in
                                TagChip(name: tag, onRemove: { model.removeTags([tag], from: [doc]) })
                            }
                        }
                    }
                    TagInput(allTags: model.allTagNames, exclude: Set(doc.tags)) { model.addTags($0, to: [doc]) }
                }

                if !model.searchText.isEmpty, let snippet = doc.snippet, !snippet.isEmpty {
                    inspectorSection("Match") {
                        snippetText(snippet).font(.callout).foregroundColor(.secondary)
                    }
                }

                inspectorSection("File") {
                    FileNameField(doc: doc)
                    Text(model.libraryRelativeName(of: (doc.path as NSString).deletingLastPathComponent))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .help(doc.path)
                }

                HStack {
                    Button("Open") { model.open([doc]) }
                    Button("Quick Look") { model.showQuickLook([doc]) }
                    Button("Show in Finder") { model.reveal([doc]) }
                }
                .controlSize(.small)

                Divider()

                Button(role: .destructive) {
                    model.requestTrash([doc])
                } label: {
                    Label("Move to Trash…", systemImage: "trash")
                }
                .controlSize(.small)
                .help("Move this PDF to the Trash (⌘⌫)")
            }
            .padding(16)
        }
    }
}

/// Editable file name. Return or clicking elsewhere renames, Esc cancels.
struct FileNameField: View {
    @EnvironmentObject private var model: AppModel
    let doc: Document
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var baseName: String { (doc.filename as NSString).deletingPathExtension }
    private var fileExtension: String { (doc.filename as NSString).pathExtension }

    var body: some View {
        HStack(spacing: 3) {
            TextField("File name", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(commit)
                .onExitCommand {
                    text = baseName
                    isFocused = false
                }
            if !fileExtension.isEmpty {
                Text("." + fileExtension).foregroundStyle(.secondary)
            }
        }
        .help("Edit to rename the file. Return to confirm, Esc to cancel.")
        .onAppear { text = baseName }
        .onChange(of: doc.filename) { _ in text = baseName }
        .onChange(of: isFocused) { focused in
            if !focused { commit() }
        }
    }

    private func commit() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != baseName else {
            text = baseName
            return
        }
        if !model.rename(doc, to: trimmed) { text = baseName }
    }
}

struct MultiDocumentInspector: View {
    @EnvironmentObject private var model: AppModel
    let docs: [Document]

    private var commonTags: [String] {
        guard let first = docs.first else { return [] }
        return first.tags.filter { tag in docs.allSatisfy { $0.tags.contains(tag) } }
    }

    private var partialTags: [String] {
        let common = Set(commonTags)
        let all = Set(docs.flatMap(\.tags)).subtracting(common)
        return all.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var sharedRating: Int? {
        let ratings = Set(docs.map(\.rating))
        return ratings.count == 1 ? ratings.first : nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZStack {
                    ForEach(Array(docs.prefix(3).enumerated()), id: \.element.id) { index, doc in
                        CoverImage(doc: doc)
                            .frame(height: 200)
                            .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
                            .rotationEffect(.degrees(Double(index - 1) * 5))
                            .offset(x: CGFloat(index - 1) * 22)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

                Text("\(docs.count) PDFs selected")
                    .font(.title3.weight(.semibold))

                inspectorSection("Rating") {
                    RatingControl(rating: sharedRating, size: 17) { model.setRating($0, for: docs) }
                }

                inspectorSection("Tags") {
                    FlowLayout(spacing: 5) {
                        ForEach(commonTags, id: \.self) { tag in
                            TagChip(name: tag, onRemove: { model.removeTags([tag], from: docs) })
                        }
                        ForEach(partialTags, id: \.self) { tag in
                            TagChip(name: tag, isPartial: true,
                                    onRemove: { model.removeTags([tag], from: docs) },
                                    onTap: { model.addTags([tag], to: docs) })
                        }
                    }
                    if !partialTags.isEmpty {
                        Text("Dashed tags are on some of the PDFs — click to add them to all.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TagInput(allTags: model.allTagNames, exclude: Set(commonTags), placeholder: "Add tag to all…") {
                        model.addTags($0, to: docs)
                    }
                }

                HStack {
                    Button("Open All") { model.open(docs) }
                    Button("Quick Look") { model.showQuickLook(docs) }
                    Button("Show in Finder") { model.reveal(docs) }
                }
                .controlSize(.small)

                Divider()

                Button(role: .destructive) {
                    model.requestTrash(docs)
                } label: {
                    Label("Move \(docs.count) PDFs to Trash…", systemImage: "trash")
                }
                .controlSize(.small)
                .help("Move the selected PDFs to the Trash (⌘⌫)")
            }
            .padding(16)
        }
    }
}
