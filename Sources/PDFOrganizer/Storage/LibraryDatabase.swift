import Foundation

struct ScannedFile {
    var path: String
    var filename: String
    var fileKey: String
    var size: Int64
    var modifiedAt: Double
    var title: String?
    var author: String?
    var pageCount: Int
    var tags: [String]
}

struct ExistingFile {
    let id: Int64
    let size: Int64
    let modifiedAt: Double
    let tags: Set<String>
}

struct DocumentQuery {
    var requiredTags: [String] = []
    var untaggedOnly = false
    var search: String? = nil
    var minRating = 0
}

/// One SQLite database per library.
/// Rating, cover page and "date added" are keyed by a content hash (`fileKey`),
/// so they survive renaming or moving the file. Tags live in Finder tags and are mirrored here.
final class LibraryDatabase: @unchecked Sendable {
    private let db: SQLiteDB

    init(url: URL) throws {
        db = try SQLiteDB(path: url.path)
        try migrate()
    }

    private func migrate() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS document(
            id INTEGER PRIMARY KEY,
            fileKey TEXT NOT NULL,
            path TEXT NOT NULL UNIQUE,
            filename TEXT NOT NULL,
            title TEXT,
            author TEXT,
            pageCount INTEGER NOT NULL DEFAULT 0,
            fileSize INTEGER NOT NULL DEFAULT 0,
            modifiedAt REAL NOT NULL DEFAULT 0,
            indexedAt REAL NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS document_fileKey ON document(fileKey);

        CREATE TABLE IF NOT EXISTS docMeta(
            fileKey TEXT PRIMARY KEY,
            rating INTEGER NOT NULL DEFAULT 0,
            coverPage INTEGER NOT NULL DEFAULT 0,
            addedAt REAL NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS documentTag(
            documentId INTEGER NOT NULL REFERENCES document(id) ON DELETE CASCADE,
            tag TEXT NOT NULL,
            PRIMARY KEY(documentId, tag)
        );
        CREATE INDEX IF NOT EXISTS documentTag_tag ON documentTag(tag);

        CREATE VIRTUAL TABLE IF NOT EXISTS documentFTS USING fts5(
            title, author, filename, tags, content,
            tokenize = 'unicode61 remove_diacritics 2'
        );

        CREATE TABLE IF NOT EXISTS tag(
            name TEXT PRIMARY KEY COLLATE NOCASE
        );

        CREATE TABLE IF NOT EXISTS smartView(
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            requiredTags TEXT NOT NULL,
            sortOrder INTEGER NOT NULL DEFAULT 0
        );
        """)

        // Columns added after the first version: add them to existing databases.
        let docMetaColumns = Set(try db.query("PRAGMA table_info(docMeta)").compactMap { $0.string("name") })
        if !docMetaColumns.contains("isbn") {
            try db.execute("ALTER TABLE docMeta ADD COLUMN isbn TEXT")
        }
        if !docMetaColumns.contains("doi") {
            try db.execute("ALTER TABLE docMeta ADD COLUMN doi TEXT")
        }
        if !docMetaColumns.contains("identifiersChecked") {
            try db.execute("ALTER TABLE docMeta ADD COLUMN identifiersChecked INTEGER NOT NULL DEFAULT 0")
        }
        if !docMetaColumns.contains("year") {
            try db.execute("ALTER TABLE docMeta ADD COLUMN year INTEGER")
        }
    }

    // MARK: - Edited info (title, author, year)

    /// After the app rewrote a PDF's info, its content fingerprint changed: copy the per-file
    /// data (rating, cover, ISBN/DOI, year, date added) to the new fingerprint and store the new
    /// size/date, so the next scan sees the file as unchanged.
    func updateAfterMetadataWrite(id: Int64, oldFileKey: String, result: PDFMetadataWriter.Result,
                                  title: String?, author: String?) throws {
        try db.transaction {
            if result.fileKey != oldFileKey {
                try db.run("""
                INSERT OR REPLACE INTO docMeta(fileKey, rating, coverPage, addedAt, isbn, doi, identifiersChecked, year)
                SELECT ?, rating, coverPage, addedAt, isbn, doi, identifiersChecked, year FROM docMeta WHERE fileKey = ?
                """, [.text(result.fileKey), .text(oldFileKey)])
            }
            try db.run("""
            UPDATE document SET fileKey = ?, fileSize = ?, modifiedAt = ?, title = ?, author = ? WHERE id = ?
            """, [.text(result.fileKey), .int(result.fileSize), .double(result.modifiedAt),
                  optional(title), optional(author), .int(id)])
            try db.run("UPDATE documentFTS SET title = ?, author = ? WHERE rowid = ?",
                       [.text(title ?? ""), .text(author ?? ""), .int(id)])
        }
    }

    /// The publication year has no standard field in a PDF, so it lives in the library (by content).
    func setYear(_ year: Int?, fileKey: String) throws {
        try db.run("""
        INSERT INTO docMeta(fileKey, year, addedAt) VALUES (?, ?, ?)
        ON CONFLICT(fileKey) DO UPDATE SET year = excluded.year
        """, [.text(fileKey), year.map { SQLValue.int(Int64($0)) } ?? SQLValue.null, .double(Date().timeIntervalSince1970)])
    }

    // MARK: - ISBN / DOI
    // Stored in docMeta (keyed by content), so they survive renames and moves.
    // An empty string means "cleared by the user": automatic detection never overwrites it.

    func documentsNeedingIdentifiers() throws -> [(fileKey: String, path: String)] {
        try db.query("""
        SELECT d.fileKey, MIN(d.path) AS path FROM document d
        JOIN docMeta m ON m.fileKey = d.fileKey
        WHERE m.identifiersChecked = 0
        GROUP BY d.fileKey
        """).compactMap { row in
            guard let key = row.string("fileKey"), let path = row.string("path") else { return nil }
            return (key, path)
        }
    }

    /// Result of automatic detection: fills only fields that are still empty.
    func storeDetectedIdentifiers(_ ids: PDFIdentifiers, fileKey: String) throws {
        try db.run("""
        UPDATE docMeta SET isbn = COALESCE(isbn, ?), doi = COALESCE(doi, ?), identifiersChecked = 1
        WHERE fileKey = ?
        """, [optional(ids.isbn), optional(ids.doi), .text(fileKey)])
    }

    /// "Detect Again": replaces fields for which something was found, keeps the others.
    func replaceIdentifiers(_ ids: PDFIdentifiers, fileKey: String) throws {
        try db.run("""
        UPDATE docMeta SET isbn = COALESCE(?, isbn), doi = COALESCE(?, doi), identifiersChecked = 1
        WHERE fileKey = ?
        """, [optional(ids.isbn), optional(ids.doi), .text(fileKey)])
    }

    /// Value typed by the user ("" = cleared).
    func setISBN(_ isbn: String, fileKey: String) throws {
        try db.run("UPDATE docMeta SET isbn = ?, identifiersChecked = 1 WHERE fileKey = ?", [.text(isbn), .text(fileKey)])
    }

    func setDOI(_ doi: String, fileKey: String) throws {
        try db.run("UPDATE docMeta SET doi = ?, identifiersChecked = 1 WHERE fileKey = ?", [.text(doi), .text(fileKey)])
    }

    // MARK: - Scanning

    func existingFiles() throws -> [String: ExistingFile] {
        let rows = try db.query("""
        SELECT d.id, d.path, d.fileSize, d.modifiedAt,
               (SELECT group_concat(t.tag, char(31)) FROM documentTag t WHERE t.documentId = d.id) AS tags
        FROM document d
        """)
        var result: [String: ExistingFile] = [:]
        for row in rows {
            guard let path = row.string("path") else { continue }
            let tags = (row.string("tags") ?? "").split(separator: "\u{1F}").map(String.init)
            result[path] = ExistingFile(id: row.int("id"), size: row.int("fileSize"),
                                        modifiedAt: row.double("modifiedAt"), tags: Set(tags))
        }
        return result
    }

    func insert(_ file: ScannedFile) throws {
        try db.transaction {
            let id = try db.run("""
            INSERT INTO document(fileKey, path, filename, title, author, pageCount, fileSize, modifiedAt, indexedAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
            """, [.text(file.fileKey), .text(file.path), .text(file.filename), optional(file.title),
                  optional(file.author), .int(Int64(file.pageCount)), .int(file.size), .double(file.modifiedAt)])
            try db.run("INSERT OR IGNORE INTO docMeta(fileKey, addedAt) VALUES (?, ?)",
                       [.text(file.fileKey), .double(Date().timeIntervalSince1970)])
            try db.run("INSERT INTO documentFTS(rowid, title, author, filename, tags, content) VALUES (?, ?, ?, ?, '', '')",
                       [.int(id), .text(file.title ?? ""), .text(file.author ?? ""), .text(file.filename)])
            try setTags(file.tags, for: id)
        }
    }

    func update(id: Int64, with file: ScannedFile) throws {
        try db.transaction {
            try db.run("""
            UPDATE document SET fileKey = ?, filename = ?, title = ?, author = ?, pageCount = ?,
                   fileSize = ?, modifiedAt = ?, indexedAt = 0
            WHERE id = ?
            """, [.text(file.fileKey), .text(file.filename), optional(file.title), optional(file.author),
                  .int(Int64(file.pageCount)), .int(file.size), .double(file.modifiedAt), .int(id)])
            try db.run("INSERT OR IGNORE INTO docMeta(fileKey, addedAt) VALUES (?, ?)",
                       [.text(file.fileKey), .double(Date().timeIntervalSince1970)])
            try db.run("UPDATE documentFTS SET title = ?, author = ?, filename = ?, content = '' WHERE rowid = ?",
                       [.text(file.title ?? ""), .text(file.author ?? ""), .text(file.filename), .int(id)])
            try setTags(file.tags, for: id)
        }
    }

    /// Updates the path after the app renamed a file, so the document keeps its id (and selection).
    func rename(id: Int64, path: String, filename: String) throws {
        try db.transaction {
            try db.run("UPDATE document SET path = ?, filename = ? WHERE id = ?", [.text(path), .text(filename), .int(id)])
            try db.run("UPDATE documentFTS SET filename = ? WHERE rowid = ?", [.text(filename), .int(id)])
        }
    }

    func delete(ids: [Int64]) throws {
        try db.transaction {
            for id in ids {
                try db.run("DELETE FROM documentFTS WHERE rowid = ?", [.int(id)])
                try db.run("DELETE FROM documentTag WHERE documentId = ?", [.int(id)])
                try db.run("DELETE FROM document WHERE id = ?", [.int(id)])
            }
        }
    }

    func setTags(_ tags: [String], for id: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM documentTag WHERE documentId = ?", [.int(id)])
            for tag in tags {
                try db.run("INSERT OR IGNORE INTO documentTag(documentId, tag) VALUES (?, ?)", [.int(id), .text(tag)])
            }
            try db.run("UPDATE documentFTS SET tags = ? WHERE rowid = ?", [.text(tags.joined(separator: " ")), .int(id)])
        }
    }

    func documentsNeedingText() throws -> [(id: Int64, path: String)] {
        try db.query("SELECT id, path FROM document WHERE indexedAt = 0 ORDER BY id DESC").compactMap { row in
            guard let path = row.string("path") else { return nil }
            return (row.int("id"), path)
        }
    }

    func setContent(_ text: String, for id: Int64) throws {
        try db.transaction {
            try db.run("UPDATE documentFTS SET content = ? WHERE rowid = ?", [.text(text), .int(id)])
            try db.run("UPDATE document SET indexedAt = ? WHERE id = ?", [.double(Date().timeIntervalSince1970), .int(id)])
        }
    }

    // MARK: - Queries

    func fetchDocuments(_ query: DocumentQuery) throws -> [Document] {
        var columns = """
        SELECT d.id, d.fileKey, d.path, d.filename, d.title, d.author, d.pageCount, d.fileSize,
               COALESCE(m.addedAt, 0) AS addedAt, COALESCE(m.rating, 0) AS rating, COALESCE(m.coverPage, 0) AS coverPage,
               m.isbn AS isbn, m.doi AS doi, COALESCE(m.identifiersChecked, 0) AS identifiersChecked,
               m.year AS year
        """
        var from = " FROM document d LEFT JOIN docMeta m ON m.fileKey = d.fileKey"
        var conditions: [String] = []
        var params: [SQLValue] = []
        var order = " ORDER BY d.filename COLLATE NOCASE"

        if let text = query.search, let match = Self.ftsQuery(text) {
            columns += ", s.snippet AS snippet"
            from += """
             JOIN (SELECT rowid AS rid,
                          bm25(documentFTS, 10.0, 6.0, 8.0, 6.0, 1.0) AS score,
                          snippet(documentFTS, -1, char(2), char(3), '…', 14) AS snippet
                   FROM documentFTS WHERE documentFTS MATCH ?) s ON s.rid = d.id
            """
            params.append(.text(match))
            order = " ORDER BY s.score"
        }

        if !query.requiredTags.isEmpty {
            let placeholders = Array(repeating: "?", count: query.requiredTags.count).joined(separator: ", ")
            conditions.append("""
            d.id IN (SELECT documentId FROM documentTag WHERE tag IN (\(placeholders))
                     GROUP BY documentId HAVING COUNT(DISTINCT tag) = \(Set(query.requiredTags).count))
            """)
            params += query.requiredTags.map { SQLValue.text($0) }
        }
        if query.untaggedOnly {
            conditions.append("d.id NOT IN (SELECT documentId FROM documentTag)")
        }
        if query.minRating > 0 {
            conditions.append("COALESCE(m.rating, 0) >= ?")
            params.append(.int(Int64(query.minRating)))
        }

        let whereClause = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
        let rows = try db.query(columns + from + whereClause + order, params)
        let tags = try tagMap()

        return rows.map { row in
            let id = row.int("id")
            return Document(
                id: id,
                fileKey: row.string("fileKey") ?? "",
                path: row.string("path") ?? "",
                filename: row.string("filename") ?? "",
                title: row.string("title"),
                author: row.string("author"),
                pageCount: Int(row.int("pageCount")),
                fileSize: row.int("fileSize"),
                addedAt: Date(timeIntervalSince1970: row.double("addedAt")),
                rating: Int(row.int("rating")),
                coverPage: Int(row.int("coverPage")),
                tags: tags[id] ?? [],
                snippet: row.string("snippet"),
                isbn: row.string("isbn").flatMap { $0.isEmpty ? nil : $0 },
                doi: row.string("doi").flatMap { $0.isEmpty ? nil : $0 },
                identifiersChecked: row.int("identifiersChecked") != 0,
                year: row.string("year").flatMap { Int($0) }
            )
        }
    }

    private func tagMap() throws -> [Int64: [String]] {
        var map: [Int64: [String]] = [:]
        for row in try db.query("SELECT documentId, tag FROM documentTag ORDER BY tag COLLATE NOCASE") {
            if let tag = row.string("tag") { map[row.int("documentId"), default: []].append(tag) }
        }
        return map
    }

    /// Turns user input into an FTS5 query: every word must match, as a prefix.
    static func ftsQuery(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        return words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " ")
    }

    /// Tags in use on PDFs plus tags created in the sidebar that aren't used yet (count 0).
    func tagCounts() throws -> [TagCount] {
        try db.query("""
        SELECT tag, SUM(n) AS n FROM (
            SELECT tag, COUNT(*) AS n FROM documentTag GROUP BY tag
            UNION ALL
            SELECT name AS tag, 0 AS n FROM tag
            WHERE name NOT IN (SELECT tag FROM documentTag)
        )
        GROUP BY tag ORDER BY tag COLLATE NOCASE
        """).compactMap { row in
            guard let tag = row.string("tag") else { return nil }
            return TagCount(name: tag, count: Int(row.int("n")))
        }
    }

    /// Remembers a tag so it stays in the sidebar even while no PDF has it.
    func createTag(_ name: String) throws {
        try db.run("INSERT OR IGNORE INTO tag(name) VALUES (?)", [.text(name)])
    }

    func deleteStoredTag(_ name: String) throws {
        try db.run("DELETE FROM tag WHERE name = ?", [.text(name)])
    }

    func renameStoredTag(_ oldName: String, to newName: String) throws {
        let exists = try db.query("SELECT name FROM tag WHERE name = ?", [.text(oldName)]).isEmpty == false
        guard exists else { return }
        try db.transaction {
            try db.run("DELETE FROM tag WHERE name = ?", [.text(oldName)])
            try db.run("INSERT OR IGNORE INTO tag(name) VALUES (?)", [.text(newName)])
        }
    }

    func documentCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM document").first?.int("n") ?? 0)
    }

    func untaggedCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) AS n FROM document WHERE id NOT IN (SELECT documentId FROM documentTag)").first?.int("n") ?? 0)
    }

    // MARK: - Rating & cover

    func setRating(_ rating: Int, fileKeys: [String]) throws {
        try db.transaction {
            for key in fileKeys {
                try db.run("""
                INSERT INTO docMeta(fileKey, rating, addedAt) VALUES (?, ?, ?)
                ON CONFLICT(fileKey) DO UPDATE SET rating = excluded.rating
                """, [.text(key), .int(Int64(rating)), .double(Date().timeIntervalSince1970)])
            }
        }
    }

    func setCoverPage(_ page: Int, fileKey: String) throws {
        try db.run("""
        INSERT INTO docMeta(fileKey, coverPage, addedAt) VALUES (?, ?, ?)
        ON CONFLICT(fileKey) DO UPDATE SET coverPage = excluded.coverPage
        """, [.text(fileKey), .int(Int64(page)), .double(Date().timeIntervalSince1970)])
    }

    // MARK: - Smart views

    func smartViews() throws -> [SmartView] {
        try db.query("SELECT id, name, requiredTags FROM smartView ORDER BY sortOrder, name COLLATE NOCASE").map { row in
            let json = Data((row.string("requiredTags") ?? "[]").utf8)
            let tags = (try? JSONDecoder().decode([String].self, from: json)) ?? []
            return SmartView(id: row.int("id"), name: row.string("name") ?? "", requiredTags: tags)
        }
    }

    @discardableResult
    func saveSmartView(_ view: SmartView) throws -> Int64 {
        let json = String(decoding: try JSONEncoder().encode(view.requiredTags), as: UTF8.self)
        if view.id == 0 {
            return try db.run("INSERT INTO smartView(name, requiredTags) VALUES (?, ?)", [.text(view.name), .text(json)])
        }
        try db.run("UPDATE smartView SET name = ?, requiredTags = ? WHERE id = ?", [.text(view.name), .text(json), .int(view.id)])
        return view.id
    }

    func deleteSmartView(_ id: Int64) throws {
        try db.run("DELETE FROM smartView WHERE id = ?", [.int(id)])
    }

    private func optional(_ value: String?) -> SQLValue {
        value.map { .text($0) } ?? .null
    }
}
