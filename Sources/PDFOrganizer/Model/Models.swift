import Foundation

struct Library: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var folders: [String]
    /// Path of the app used to open PDFs in this library. `nil` = use the global default.
    var viewerAppPath: String? = nil
    /// Add the names of the subfolders a PDF is in (below the managed folder) as tags.
    var tagFromSubfolders = false
    /// How many subfolder levels become tags; 0 = all levels.
    var subfolderTagDepth = 0
}

extension Library {
    enum CodingKeys: String, CodingKey {
        case id, name, folders, viewerAppPath, tagFromSubfolders, subfolderTagDepth
    }

    /// Tolerates libraries.json files written by older versions (missing keys get defaults).
    /// Declared in an extension so the memberwise initializer is kept.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        folders = try container.decodeIfPresent([String].self, forKey: .folders) ?? []
        viewerAppPath = try container.decodeIfPresent(String.self, forKey: .viewerAppPath)
        tagFromSubfolders = try container.decodeIfPresent(Bool.self, forKey: .tagFromSubfolders) ?? false
        subfolderTagDepth = try container.decodeIfPresent(Int.self, forKey: .subfolderTagDepth) ?? 0
    }
}

struct Document: Identifiable, Hashable {
    let id: Int64
    var fileKey: String
    var path: String
    var filename: String
    var title: String?
    var author: String?
    var pageCount: Int
    var fileSize: Int64
    var addedAt: Date
    var rating: Int
    var coverPage: Int
    var tags: [String]
    /// Full-text search excerpt; match is wrapped in \u{2} … \u{3}.
    var snippet: String?
    /// ISBN-13 (digits only), detected or entered by the user.
    var isbn: String? = nil
    var doi: String? = nil
    /// Whether automatic ISBN/DOI detection has run for this file.
    var identifiersChecked = false
    /// Publication year (stored in the library; PDFs have no standard field for it).
    var year: Int? = nil

    var url: URL { URL(fileURLWithPath: path) }

    /// PDF metadata titles are often junk ("Microsoft Word - x.docx"), so fall back to the file name.
    var displayTitle: String {
        let base = (filename as NSString).deletingPathExtension
        guard let title, title.count >= 3 else { return base }
        let lower = title.lowercased()
        let junk = ["untitled", "microsoft word", "powerpoint", ".doc", ".pdf", ".tex", ".dvi", "layout 1"]
        if junk.contains(where: { lower.contains($0) }) { return base }
        return title
    }
}

struct SmartView: Identifiable, Hashable {
    var id: Int64
    var name: String
    var requiredTags: [String]
}

struct TagCount: Identifiable, Hashable {
    let name: String
    let count: Int
    var id: String { name }
}

struct DocumentGroup: Identifiable {
    let id: String
    let name: String
    let documents: [Document]
    let isOther: Bool
}

enum SidebarItem: Hashable {
    case all
    case untagged
    case tag(String)
    case smartView(Int64)
}

enum DocumentSort: String, CaseIterable, Identifiable {
    case relevance, title, author, dateAdded, rating

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relevance: return "Relevance (when searching)"
        case .title: return "Title"
        case .author: return "Author"
        case .dateAdded: return "Date Added"
        case .rating: return "Rating"
        }
    }

    func areInIncreasingOrder(_ a: Document, _ b: Document) -> Bool {
        let byTitle = a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
        switch self {
        case .relevance, .title:
            return byTitle
        case .author:
            let x = a.author ?? "", y = b.author ?? ""
            if x == y { return byTitle }
            if x.isEmpty { return false }
            if y.isEmpty { return true }
            return x.localizedStandardCompare(y) == .orderedAscending
        case .dateAdded:
            if a.addedAt == b.addedAt { return byTitle }
            return a.addedAt > b.addedAt
        case .rating:
            if a.rating == b.rating { return byTitle }
            return a.rating > b.rating
        }
    }
}

enum ActiveSheet: Identifiable {
    case newLibrary
    case editLibrary(UUID)
    case newSmartView(prefill: [String])
    case editSmartView(Int64)
    case tagEditor
    case coverPicker(Int64)
    case renameTag(String)
    case newTag
    case renameFile(Int64)
    case editInfo(Int64)

    var id: String {
        switch self {
        case .newLibrary: return "newLibrary"
        case .editLibrary(let id): return "editLibrary-\(id)"
        case .newSmartView: return "newSmartView"
        case .editSmartView(let id): return "editSmartView-\(id)"
        case .tagEditor: return "tagEditor"
        case .coverPicker(let id): return "coverPicker-\(id)"
        case .renameTag(let tag): return "renameTag-\(tag)"
        case .newTag: return "newTag"
        case .renameFile(let id): return "renameFile-\(id)"
        case .editInfo(let id): return "editInfo-\(id)"
        }
    }
}
