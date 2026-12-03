import AppKit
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

    /// "2019 · 320 pages · 12.4 MB"
    private var infoLine: String {
        var parts: [String] = []
        if let year = doc.year { parts.append(String(year)) }
        parts.append("\(doc.pageCount) pages")
        parts.append(ByteCountFormatter.string(fromByteCount: doc.fileSize, countStyle: .file))
        return parts.joined(separator: " · ")
    }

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
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(doc.displayTitle)
                            .font(.title3.weight(.semibold))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            model.activeSheet = .editInfo(doc.id)
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Edit title, author and publication year")
                    }
                    if let author = doc.author {
                        Text(author).foregroundStyle(.secondary)
                    }
                    Text(infoLine)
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

                inspectorSection("Identifiers") {
                    IdentifierField(
                        label: "ISBN",
                        value: doc.isbn,
                        placeholder: doc.identifiersChecked ? "None found" : "Detecting…",
                        linkFor: { text in
                            IdentifierExtractor.normalizeISBN(text)
                                .flatMap { URL(string: "https://openlibrary.org/isbn/\($0)") }
                        },
                        linkHelp: "Show this ISBN on Open Library"
                    ) { model.setISBN($0, for: doc) }
                    IdentifierField(
                        label: "DOI",
                        value: doc.doi,
                        placeholder: doc.identifiersChecked ? "None found" : "Detecting…",
                        linkFor: { text in
                            IdentifierExtractor.normalizeDOI(text)
                                .flatMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
                                .flatMap { URL(string: "https://doi.org/\($0)") }
                        },
                        linkHelp: "Open this DOI (doi.org)"
                    ) { model.setDOI($0, for: doc) }
                    HStack {
                        if doc.identifiersChecked && doc.isbn == nil && doc.doi == nil {
                            Text("No ISBN or DOI found in this PDF's text.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Detect Again") { model.redetectIdentifiers(for: doc) }
                            .controlSize(.small)
                            .help("Search the PDF for an ISBN and DOI again")
                    }
                }

                if !model.searchText.isEmpty, let snippet = doc.snippet, !snippet.isEmpty {
                    inspectorSection("Match") {
                        snippetText(snippet).font(.callout).foregroundColor(.secondary)
                    }
                }

                inspectorSection("File") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(doc.filename)
                            .textSelection(.enabled)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Rename…") { model.activeSheet = .renameFile(doc.id) }
                            .controlSize(.small)
                            .help("Rename the file on disk")
                    }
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

/// "Edit Info" dialog: title and author go into the PDF file, the year into the library.
struct EditInfoSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let doc: Document

    @State private var title = ""
    @State private var author = ""
    @State private var yearText = ""
    @State private var errorText: String?
    @State private var isSaving = false
    @State private var isLookingUp = false
    @State private var lookupNote: String?

    private var canAutofill: Bool { doc.isbn != nil || doc.doi != nil }

    /// "DOI 10.1038/… and ISBN 978…" for the button's help text.
    private var identifierDescription: String {
        [doc.doi.map { "DOI \($0)" }, doc.isbn.map { "ISBN \($0)" }].compactMap { $0 }.joined(separator: " and ")
    }

    private static let maxYear = Calendar.current.component(.year, from: Date()) + 1

    /// nil = empty; .some(nil) = invalid
    private var parsedYear: Int?? {
        let trimmed = yearText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .some(nil) }
        guard trimmed.count == 4, let year = Int(trimmed), (1000...Self.maxYear).contains(year) else { return nil }
        return .some(year)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Edit Info").font(.headline)
                Spacer()
                if canAutofill {
                    if isLookingUp {
                        ProgressView().controlSize(.small)
                    }
                    Button(action: autofill) {
                        Label("Autofill", systemImage: "wand.and.stars")
                    }
                    .disabled(isLookingUp || isSaving)
                    .help("Look up \(identifierDescription) online and fill in title, author(s) and year")
                }
            }

            if let lookupNote {
                Text(lookupNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Title").gridColumnAlignment(.trailing)
                    TextField("Title", text: $title)
                }
                GridRow {
                    Text("Author(s)")
                    TextField("e.g. Jane Doe; John Smith", text: $author)
                }
                GridRow {
                    Text("Year")
                    HStack {
                        TextField("e.g. 2019", text: $yearText)
                            .frame(width: 80)
                        if parsedYear == nil {
                            Text("Enter a 4-digit year")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(isSaving || isLookingUp)

            Text("Title and author are saved into the PDF file itself, so other apps (e.g. Preview) see them too. PDFs have no standard field for the publication year, so the year is stored in this library.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if isSaving {
                    ProgressView().controlSize(.small)
                    Text("Saving…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button("OK", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || isLookingUp || parsedYear == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            title = doc.displayTitle
            author = doc.author ?? ""
            yearText = doc.year.map(String.init) ?? ""
        }
    }

    /// Looks up the DOI/ISBN online and puts the results into the fields (nothing is saved yet).
    /// Fields for which nothing was found keep their current value.
    private func autofill() {
        isLookingUp = true
        errorText = nil
        lookupNote = nil
        let isbn = doc.isbn
        let doi = doc.doi
        Task { @MainActor in
            do {
                let info = try await MetadataLookup.lookup(isbn: isbn, doi: doi)
                var filled: [String] = []
                if let foundTitle = info.title {
                    title = foundTitle
                    filled.append("title")
                }
                if !info.authors.isEmpty {
                    author = info.authors.joined(separator: "; ")
                    filled.append(info.authors.count == 1 ? "author" : "authors")
                }
                if let foundYear = info.year {
                    yearText = String(foundYear)
                    filled.append("year")
                }
                lookupNote = "Filled in \(filled.joined(separator: ", ")) from \(info.source). Check the fields, then click OK to save."
            } catch {
                errorText = error.localizedDescription
            }
            isLookingUp = false
        }
    }

    private func save() {
        guard let year = parsedYear else { return }
        isSaving = true
        errorText = nil
        Task { @MainActor in
            if let message = await model.saveInfo(for: doc, title: title, author: author, year: year) {
                errorText = message
                isSaving = false
            } else {
                dismiss()
            }
        }
    }
}

/// Rename dialog for a PDF file, used by the detail panel, the thumbnail context menu
/// and the Document menu. The extension is kept; errors are shown inside the dialog.
struct RenameFileSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let doc: Document
    @State private var name = ""
    @State private var errorText: String?

    private var fileExtension: String { (doc.filename as NSString).pathExtension }
    private var baseName: String { (doc.filename as NSString).deletingPathExtension }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename “\(doc.filename)”")
                .font(.headline)
                .lineLimit(2)
            HStack(spacing: 3) {
                TextField("File name", text: $name)
                    .textFieldStyle(.roundedBorder)
                if !fileExtension.isEmpty {
                    Text("." + fileExtension).foregroundStyle(.secondary)
                }
            }
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Tags, rating, cover and ISBN/DOI stay with the file.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    if let message = model.rename(doc, to: trimmedName) {
                        errorText = message
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty || trimmedName == baseName)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { name = baseName }
        .onChange(of: name) { _ in errorText = nil }
    }
}

/// Editable ISBN / DOI row. Return, clicking elsewhere or clicking the ↗ button saves; Esc cancels.
struct IdentifierField: View {
    let label: String
    let value: String?
    let placeholder: String
    /// Builds the lookup URL from the text in the field (nil if it isn't a valid ISBN/DOI).
    let linkFor: (String) -> URL?
    let linkHelp: String
    let onCommit: (String) -> Bool

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit { commit() }
                .onExitCommand {
                    text = value ?? ""
                    isFocused = false
                }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: openLink) {
                    Image(systemName: "arrow.up.right.square")
                }
                .buttonStyle(.borderless)
                .help(linkHelp)
            }
        }
        .onAppear { text = value ?? "" }
        .onChange(of: value) { newValue in text = newValue ?? "" }
        .onChange(of: isFocused) { focused in
            if !focused { commit() }
        }
    }

    /// Saves the field and returns false if the entered value was rejected.
    @discardableResult
    private func commit() -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (value ?? "") else { return true }
        if onCommit(trimmed) { return true }
        text = value ?? ""
        return false
    }

    /// The ↗ button: save what's in the field first (as if it lost focus), then open the link
    /// for exactly that value. Nothing opens if the value was rejected.
    private func openLink() {
        let entered = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard commit(), let url = linkFor(entered) else { return }
        NSWorkspace.shared.open(url)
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
