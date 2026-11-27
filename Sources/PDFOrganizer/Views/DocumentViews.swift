import AppKit
import SwiftUI

/// Cover thumbnail; renders lazily via `CoverCache`.
struct CoverImage: View {
    let doc: Document
    var page: Int? = nil
    @State private var image: NSImage?

    private var pageIndex: Int { page ?? doc.coverPage }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .overlay(Rectangle().stroke(Color.black.opacity(0.12), lineWidth: 0.5))
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.secondary.opacity(0.12))
                    .aspectRatio(0.71, contentMode: .fit)
                    .overlay(Image(systemName: "doc.richtext").font(.title).foregroundStyle(.tertiary))
            }
        }
        .task(id: "\(doc.fileKey)#\(pageIndex)") {
            image = await CoverCache.shared.cover(for: doc.url, fileKey: doc.fileKey, page: pageIndex)?.image
        }
    }
}

struct DocumentCell: View {
    let doc: Document
    let isSelected: Bool
    let coverWidth: CGFloat
    let showSnippet: Bool

    var body: some View {
        VStack(spacing: 5) {
            CoverImage(doc: doc)
                .frame(width: coverWidth, height: coverWidth * 1.42, alignment: .bottom)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
                )

            Text(doc.displayTitle)
                .font(.callout)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isSelected ? Color.accentColor : Color.clear)
                )

            if doc.rating > 0 {
                StarsView(rating: doc.rating)
            }
            if !doc.tags.isEmpty {
                Text(doc.tags.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if showSnippet, let snippet = doc.snippet, !snippet.isEmpty {
                snippetText(snippet)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
            }
        }
        .frame(width: coverWidth + 12)
        .contentShape(Rectangle())
        .help(doc.path)
    }
}

struct StarsView: View {
    let rating: Int

    var body: some View {
        HStack(spacing: 1) {
            ForEach(0..<rating, id: \.self) { _ in Image(systemName: "star.fill") }
        }
        .font(.system(size: 9))
        .foregroundStyle(.orange)
    }
}

/// Clickable 5-star control. `rating == nil` means "mixed" (multiple selection).
/// Clicking the current rating again clears it.
struct RatingControl: View {
    let rating: Int?
    var size: CGFloat = 15
    let onChange: (Int) -> Void
    @State private var hovered: Int?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { star in
                let filled = star <= (hovered ?? rating ?? 0)
                Image(systemName: filled ? "star.fill" : "star")
                    .font(.system(size: size))
                    .foregroundStyle(filled ? Color.orange : Color.secondary)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hovered = star } else if hovered == star { hovered = nil }
                    }
                    .onTapGesture { onChange(rating == star ? 0 : star) }
            }
            if rating == nil {
                Text("mixed").font(.caption).foregroundStyle(.secondary)
            }
        }
        .help("Click a star to rate; click the same star again to clear")
    }
}

/// Renders an FTS snippet with the matched words in bold.
func snippetText(_ snippet: String) -> Text {
    var result = Text("")
    var buffer = ""
    var bold = false

    func flush() {
        guard !buffer.isEmpty else { return }
        let part = Text(buffer)
        result = result + (bold ? part.bold().foregroundColor(.primary) : part)
        buffer = ""
    }

    for character in snippet {
        if character == "\u{2}" {
            flush(); bold = true
        } else if character == "\u{3}" {
            flush(); bold = false
        } else {
            buffer.append(character)
        }
    }
    flush()
    return result
}
