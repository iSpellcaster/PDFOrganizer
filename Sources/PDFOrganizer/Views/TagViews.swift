import AppKit
import SwiftUI

/// Wraps its children onto multiple lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            width = max(width, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct TagChip: View {
    let name: String
    var isPartial = false
    var isActive = true
    var onRemove: (() -> Void)? = nil
    var onTap: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            Text(name).lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.plain)
                .help("Remove tag")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.accentColor.opacity(fillOpacity)))
        .overlay(
            Capsule().strokeBorder(
                Color.accentColor.opacity(isPartial || !isActive ? 0.5 : 0),
                style: StrokeStyle(lineWidth: 1, dash: isPartial ? [3] : [])
            )
        )
        .contentShape(Capsule())
        .onTapGesture { onTap?() }
    }

    private var fillOpacity: Double {
        if !isActive { return 0 }
        return isPartial ? 0.08 : 0.2
    }
}

/// Text field with autocomplete from existing tags.
/// Return adds the typed tag(s); commas separate several tags.
struct TagInput: View {
    let allTags: [String]
    var exclude: Set<String> = []
    var placeholder = "Add tag…"
    var focusOnAppear = false
    let onAdd: ([String]) -> Void

    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var suggestions: [String] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let excluded = Set(exclude.map { $0.lowercased() })
        let lowerQuery = query.lowercased()
        let matches = allTags.filter { !excluded.contains($0.lowercased()) && $0.localizedCaseInsensitiveContains(query) }
        let sorted = matches.sorted { a, b in
            let aPrefix = a.lowercased().hasPrefix(lowerQuery), bPrefix = b.lowercased().hasPrefix(lowerQuery)
            if aPrefix != bPrefix { return aPrefix }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return Array(sorted.prefix(8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onSubmit(commit)

            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button {
                            onAdd([suggestion])
                            text = ""
                            isFocused = true
                        } label: {
                            Label(suggestion, systemImage: "tag")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
            }
        }
        .onAppear {
            if focusOnAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { isFocused = true }
            }
        }
    }

    private func commit() {
        let parts = text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        // Reuse the existing spelling of a tag if it only differs in case.
        let resolved = parts.map { part in
            allTags.first { $0.caseInsensitiveCompare(part) == .orderedSame } ?? part
        }
        onAdd(resolved)
        text = ""
        isFocused = true
    }
}

/// ⌘T / T: quick tagging for the current selection.
struct TagEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        let docs = model.selectedDocuments
        VStack(alignment: .leading, spacing: 12) {
            Text(docs.count == 1 ? "Tags for “\(docs[0].displayTitle)”" : "Tags for \(docs.count) PDFs")
                .font(.headline)
                .lineLimit(2)

            TagInput(
                allTags: model.allTagNames,
                exclude: Set(commonTags(docs)),
                placeholder: "Type a tag and press Return…",
                focusOnAppear: true
            ) { model.addTags($0, to: model.selectedDocuments) }

            Text("All tags — click to add or remove")
                .font(.caption)
                .foregroundStyle(.secondary)

            ScrollView {
                FlowLayout(spacing: 6) {
                    ForEach(model.allTagNames, id: \.self) { tag in
                        let count = docs.filter { $0.tags.contains(tag) }.count
                        TagChip(
                            name: tag,
                            isPartial: count > 0 && count < docs.count,
                            isActive: count > 0,
                            onTap: {
                                if count == docs.count {
                                    model.removeTags([tag], from: model.selectedDocuments)
                                } else {
                                    model.addTags([tag], to: model.selectedDocuments)
                                }
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 100, maxHeight: 260)

            HStack {
                Text("Tags are saved as Finder tags.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func commonTags(_ docs: [Document]) -> [String] {
        guard let first = docs.first else { return [] }
        return first.tags.filter { tag in docs.allSatisfy { $0.tags.contains(tag) } }
    }
}

struct RenameTagSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let oldName: String
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Tag “\(oldName)”").font(.headline)
            TextField("New name", text: $newName)
                .textFieldStyle(.roundedBorder)
            Text("Updates the Finder tag on every PDF in this library.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    model.renameTag(oldName, to: newName)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { newName = oldName }
    }
}
