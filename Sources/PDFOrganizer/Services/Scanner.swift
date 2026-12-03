import Foundation
import PDFKit
import CryptoKit

/// Moves (or copies) PDFs dropped onto a library view into the library and tags them.
/// Runs off the main thread so large files or other volumes don't block the UI.
enum FileImporter {
    struct Result: Sendable {
        var imported: [String] = []
        var failures: [String] = []
    }

    static func importFiles(_ files: [URL], into destination: String, libraryRoots: [String],
                            tags: [String], copy: Bool) -> Result {
        let fileManager = FileManager.default
        var result = Result()
        for source in files {
            let path = source.standardizedFileURL.path
            let alreadyInLibrary = libraryRoots.contains { path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
            var target = source
            if !alreadyInLibrary {
                target = uniqueURL(for: source.lastPathComponent, in: destination)
                do {
                    if copy {
                        try fileManager.copyItem(at: source, to: target)
                    } else {
                        try fileManager.moveItem(at: source, to: target)
                    }
                } catch {
                    result.failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
                    continue
                }
            }
            if !tags.isEmpty {
                let current = FinderTags.read(target)
                let merged = Scanner.mergeTags(current, tags)
                if merged != current { try? FinderTags.write(merged, to: target) }
            }
            result.imported.append(target.standardizedFileURL.path)
        }
        return result
    }

    /// "Book.pdf" → "Book 2.pdf", "Book 3.pdf", … if the name is taken.
    static func uniqueURL(for name: String, in folder: String) -> URL {
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }
}

/// Walks the library folders, keeps the database in sync, and extracts text for full-text search.
/// Runs off the main thread; checks for cancellation between files.
enum Scanner {
    typealias Report = @Sendable (_ message: String, _ refresh: Bool) -> Void

    private struct PDFInfo {
        var title: String?
        var author: String?
        var pageCount: Int
    }

    /// - Parameter subfolderTagDepth: `nil` = don't create tags from subfolders; 0 = all levels; n = first n levels.
    ///   Folder tags are added to PDFs that are new to the library (including moved files).
    static func scan(folders: [String], subfolderTagDepth: Int?, db: LibraryDatabase, report: Report) throws {
        let fileManager = FileManager.default
        let existing = try db.existingFiles()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .tagNamesKey]

        var seen = Set<String>()
        var availableRoots: [String] = []
        var processed = 0
        var changed = 0

        for folder in folders {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            availableRoots.append(folder)

            guard let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: folder, isDirectory: true),
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            while let url = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                guard url.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }

                let path = url.standardizedFileURL.path
                guard seen.insert(path).inserted else { continue }
                processed += 1

                let size = Int64(values.fileSize ?? 0)
                let modifiedAt = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                var tags = values.tagNames ?? []

                if let known = existing[path], known.size == size, abs(known.modifiedAt - modifiedAt) < 1 {
                    // Unchanged file: only sync Finder tags (they can change without touching mtime).
                    if known.tags != Set(tags) { try db.setTags(tags, for: known.id) }
                    if processed % 250 == 0 { report("Checking… \(processed) PDFs", false) }
                    continue
                }

                // New to the library: add tags for the subfolders it is in.
                if existing[path] == nil, let depth = subfolderTagDepth,
                   let root = root(of: path, in: folders) {
                    let merged = mergeTags(tags, folderTags(for: path, root: root, depth: depth))
                    if merged != tags, (try? FinderTags.write(merged, to: url)) != nil {
                        tags = merged
                    }
                }

                let info = autoreleasepool { readInfo(url: url) }
                let file = ScannedFile(
                    path: path,
                    filename: url.lastPathComponent,
                    fileKey: fileKey(url: url, size: size),
                    size: size,
                    modifiedAt: modifiedAt,
                    title: info.title,
                    author: info.author,
                    pageCount: info.pageCount,
                    tags: tags
                )
                if let known = existing[path] {
                    try db.update(id: known.id, with: file)
                } else {
                    try db.insert(file)
                }
                changed += 1
                report("Scanning… \(processed) PDFs", changed % 25 == 0)
            }
        }

        // Remove files that disappeared. Folders that are currently unavailable
        // (e.g. an unplugged external drive) are left alone.
        var removed: [Int64] = []
        for (path, known) in existing where !seen.contains(path) {
            let underAvailableRoot = availableRoots.contains { isPath(path, inside: $0) }
            let underAnyRoot = folders.contains { isPath(path, inside: $0) }
            if underAvailableRoot || !underAnyRoot { removed.append(known.id) }
        }
        if !removed.isEmpty { try db.delete(ids: removed) }
    }

    static func indexText(db: LibraryDatabase, report: Report) throws {
        let pending = try db.documentsNeedingText()
        for (index, item) in pending.enumerated() {
            try Task.checkCancellation()
            if index % 3 == 0 { report("Indexing text \(index + 1) of \(pending.count)", false) }
            let text = autoreleasepool { extractText(url: URL(fileURLWithPath: item.path)) }
            try db.setContent(text, for: item.id)
        }
    }

    /// Detects ISBN/DOI for files not checked yet (new files, and every file of libraries
    /// created before this feature existed). Never overwrites values the user entered.
    static func detectIdentifiers(db: LibraryDatabase, report: Report) throws {
        let pending = try db.documentsNeedingIdentifiers()
        for (index, item) in pending.enumerated() {
            try Task.checkCancellation()
            if index % 5 == 0 {
                report("Detecting ISBN/DOI \(index + 1) of \(pending.count)", index > 0 && index % 50 == 0)
            }
            let ids = autoreleasepool { IdentifierExtractor.extract(from: URL(fileURLWithPath: item.path)) }
            try db.storeDetectedIdentifiers(ids, fileKey: item.fileKey)
        }
    }

    /// Adds subfolder tags to every PDF already in the library (used when the setting is switched on).
    /// Only adds tags, never removes any.
    static func applyFolderTags(folders: [String], depth: Int, db: LibraryDatabase, report: Report) throws {
        let files = try db.existingFiles()
        var done = 0
        for (path, file) in files {
            try Task.checkCancellation()
            guard let root = root(of: path, in: folders) else { continue }
            let wanted = folderTags(for: path, root: root, depth: depth)
            guard !wanted.isEmpty else { continue }

            let url = URL(fileURLWithPath: path)
            let current = FinderTags.read(url)
            let merged = mergeTags(current, wanted)
            if merged != current, (try? FinderTags.write(merged, to: url)) != nil {
                try db.setTags(merged, for: file.id)
            }
            done += 1
            if done % 50 == 0 { report("Adding folder tags… \(done) PDFs", true) }
        }
    }

    // MARK: - Helpers

    /// Names of the folders between the managed folder and the file, e.g.
    /// root `/Studies`, file `/Studies/Math/Linear Algebra/x.pdf` → ["Math", "Linear Algebra"].
    static func folderTags(for path: String, root: String, depth: Int) -> [String] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return [] }
        var folders = path.dropFirst(prefix.count)
            .split(separator: "/")
            .dropLast()                       // the file name
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if depth > 0 { folders = Array(folders.prefix(depth)) }
        return folders
    }

    /// Adds `new` tags to `existing`, ignoring case-insensitive duplicates.
    static func mergeTags(_ existing: [String], _ new: [String]) -> [String] {
        var result = existing
        for tag in new where !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            result.append(tag)
        }
        return result
    }

    /// The most specific managed folder containing the path (relevant if folders are nested).
    private static func root(of path: String, in folders: [String]) -> String? {
        folders.filter { isPath(path, inside: $0) }.max { $0.count < $1.count }
    }

    private static func isPath(_ path: String, inside root: String) -> Bool {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix)
    }

    private static func readInfo(url: URL) -> PDFInfo {
        guard let pdf = PDFDocument(url: url) else { return PDFInfo(pageCount: 0) }
        let attributes = pdf.documentAttributes ?? [:]
        return PDFInfo(
            title: clean(attributes[PDFDocumentAttribute.titleAttribute] as? String),
            author: clean(attributes[PDFDocumentAttribute.authorAttribute] as? String),
            pageCount: pdf.pageCount
        )
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func extractText(url: URL, maxPages: Int = 1500, maxCharacters: Int = 3_000_000) -> String {
        guard let pdf = PDFDocument(url: url), !pdf.isLocked else { return "" }
        var parts: [String] = []
        var total = 0
        for index in 0..<min(pdf.pageCount, maxPages) {
            let pageText: String? = autoreleasepool { pdf.page(at: index)?.string }
            if let pageText {
                parts.append(pageText)
                total += pageText.utf16.count
            }
            if total >= maxCharacters { break }
        }
        return parts.joined(separator: "\n")
    }

    /// Fast content fingerprint: size + SHA-256 of the first and last MB.
    /// Identifies a file even after it was renamed or moved.
    static func fileKey(url: URL, size: Int64) -> String {
        var hasher = SHA256()
        withUnsafeBytes(of: size.littleEndian) { hasher.update(bufferPointer: $0) }
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            let chunk = 1 << 20
            if let head = try? handle.read(upToCount: chunk) { hasher.update(data: head) }
            if size > Int64(chunk) {
                let offset = UInt64(max(Int64(chunk), size - Int64(chunk)))
                if (try? handle.seek(toOffset: offset)) != nil, let tail = try? handle.read(upToCount: chunk) {
                    hasher.update(data: tail)
                }
            }
        } else {
            hasher.update(data: Data(url.path.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
