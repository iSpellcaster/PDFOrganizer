import AppKit
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    // MARK: Libraries
    @Published private(set) var libraries: [Library] = []
    @Published var currentLibraryID: UUID? {
        didSet {
            guard oldValue != currentLibraryID else { return }
            UserDefaults.standard.set(currentLibraryID?.uuidString, forKey: "currentLibrary")
            openCurrentLibrary()
        }
    }

    // MARK: Navigation & filters
    @Published var sidebarSelection: SidebarItem? = .all {
        didSet { if oldValue != sidebarSelection { reload() } }
    }
    @Published var searchText = "" {
        didSet { if oldValue != searchText { reload() } }
    }
    @Published var sort: DocumentSort = .relevance {
        didSet { if oldValue != sort { reload() } }
    }
    @Published var minRating = 0 {
        didSet { if oldValue != minRating { reload() } }
    }

    // MARK: Content
    @Published private(set) var documents: [Document] = []
    @Published private(set) var groups: [DocumentGroup] = []
    @Published private(set) var tagCounts: [TagCount] = []
    @Published private(set) var smartViews: [SmartView] = []
    @Published private(set) var totalCount = 0
    @Published private(set) var untaggedCount = 0
    @Published var selection: Set<Int64> = []
    @Published var collapsedGroups: Set<String> = []
    @Published private(set) var scanStatus: String?

    // MARK: UI state
    @Published var activeSheet: ActiveSheet?
    @Published var quickLookURL: URL?
    @Published private(set) var quickLookItems: [URL] = []
    @Published var errorMessage: String?
    /// PDFs waiting for the user to confirm "Move to Trash".
    @Published var pendingTrash: [Document]?
    /// Tag waiting for the user to confirm "Delete Tag" (only asked when PDFs use it).
    @Published var pendingTagDeletion: TagCount?

    private(set) var db: LibraryDatabase?
    private(set) var displayOrder: [Int64] = []
    private var documentsByID: [Int64: Document] = [:]
    private var selectionAnchor: Int64?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var rescanDebounce: Task<Void, Never>?
    private var watcher: FolderWatcher?
    private var keyMonitor: Any?
    /// Paths of just-imported files; selected once the scan has picked them up.
    private var pendingSelectionPaths: Set<String> = []
    weak var mainWindow: NSWindow?

    init() {
        libraries = LibraryRegistry.load()
        let saved = UserDefaults.standard.string(forKey: "currentLibrary").flatMap { UUID(uuidString: $0) }
        currentLibraryID = libraries.first(where: { $0.id == saved })?.id ?? libraries.first?.id
        openCurrentLibrary()
    }

    var currentLibrary: Library? {
        libraries.first { $0.id == currentLibraryID }
    }

    var allTagNames: [String] { tagCounts.map(\.name) }

    var title: String {
        switch sidebarSelection ?? .all {
        case .all: return "All PDFs"
        case .untagged: return "Untagged"
        case .tag(let tag): return tag
        case .smartView(let id): return smartViews.first { $0.id == id }?.name ?? "Smart View"
        }
    }

    var selectedDocuments: [Document] {
        documents.filter { selection.contains($0.id) }
    }

    func document(_ id: Int64) -> Document? { documentsByID[id] }

    var effectiveViewerPath: String? {
        if let path = currentLibrary?.viewerAppPath, !path.isEmpty { return path }
        let path = UserDefaults.standard.string(forKey: "defaultViewerPath") ?? ""
        return path.isEmpty ? nil : path
    }

    // MARK: - Library management

    func saveLibrary(_ library: Library) {
        if let index = libraries.firstIndex(where: { $0.id == library.id }) {
            let old = libraries[index]
            let foldersChanged = old.folders != library.folders
            let folderTaggingEnabled = library.tagFromSubfolders &&
                (!old.tagFromSubfolders || old.subfolderTagDepth != library.subfolderTagDepth)
            libraries[index] = library
            persistLibraries()
            if library.id == currentLibraryID && (foldersChanged || folderTaggingEnabled) {
                if foldersChanged { startWatching(library) }
                rescan(applyFolderTagsToExisting: folderTaggingEnabled)
            }
        } else {
            libraries.append(library)
            persistLibraries()
            currentLibraryID = library.id
        }
    }

    func deleteLibrary(_ id: UUID) {
        libraries.removeAll { $0.id == id }
        persistLibraries()
        if currentLibraryID == id {
            currentLibraryID = libraries.first?.id
            if currentLibraryID == nil { openCurrentLibrary() }
        }
        LibraryRegistry.deleteDatabase(for: id)
    }

    private func persistLibraries() {
        do { try LibraryRegistry.save(libraries) } catch { errorMessage = error.localizedDescription }
    }

    private func openCurrentLibrary() {
        scanTask?.cancel()
        scanStatus = nil
        watcher = nil
        db = nil
        selection = []
        selectionAnchor = nil
        guard let library = currentLibrary else {
            refreshSidebar()
            reload()
            return
        }
        do {
            db = try LibraryDatabase(url: AppPaths.database(for: library.id))
        } catch {
            errorMessage = "Could not open library: \(error.localizedDescription)"
            return
        }
        refreshSidebar()
        if sidebarSelection != .all { sidebarSelection = .all } else { reload() }
        startWatching(library)
        rescan()
    }

    // MARK: - Scanning

    /// - Parameter applyFolderTagsToExisting: also add subfolder tags to PDFs already in the library
    ///   (when the "tags from subfolders" setting was just switched on or changed).
    func rescan(applyFolderTagsToExisting: Bool = false) {
        guard let db, let library = currentLibrary else { return }
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration
        let folders = library.folders
        let tagDepth: Int? = library.tagFromSubfolders ? library.subfolderTagDepth : nil
        let model = self
        scanStatus = "Scanning…"

        let report: Scanner.Report = { message, refresh in
            Task { @MainActor in model.scanProgress(message, refresh: refresh, generation: generation) }
        }
        scanTask = Task.detached(priority: .utility) {
            do {
                try Scanner.scan(folders: folders, subfolderTagDepth: tagDepth, db: db, report: report)
                if applyFolderTagsToExisting, let tagDepth {
                    try Scanner.applyFolderTags(folders: folders, depth: tagDepth, db: db, report: report)
                }
                await model.scanFinished(generation: generation)
                try Scanner.indexText(db: db, report: report)
                try Scanner.detectIdentifiers(db: db, report: report)
                await model.indexingFinished(generation: generation)
            } catch is CancellationError {
            } catch {
                await model.scanFailed(error, generation: generation)
            }
        }
    }

    private func scanProgress(_ message: String, refresh: Bool, generation: Int) {
        guard generation == scanGeneration else { return }
        scanStatus = message
        if refresh {
            refreshSidebar()
            reload()
        }
    }

    private func scanFinished(generation: Int) {
        guard generation == scanGeneration else { return }
        refreshSidebar()
        reload()
        if !pendingSelectionPaths.isEmpty {
            let ids = documents.filter { pendingSelectionPaths.contains($0.path) }.map(\.id)
            if !ids.isEmpty {
                selection = Set(ids)
                selectionAnchor = ids.first
            }
            pendingSelectionPaths = []
        }
    }

    private func indexingFinished(generation: Int) {
        guard generation == scanGeneration else { return }
        scanStatus = nil
        reload()   // shows new search matches and detected ISBNs/DOIs
    }

    private func scanFailed(_ error: Error, generation: Int) {
        guard generation == scanGeneration else { return }
        scanStatus = nil
        errorMessage = "Scanning failed: \(error.localizedDescription)"
    }

    private func startWatching(_ library: Library) {
        let paths = library.folders.filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { watcher = nil; return }
        let model = self
        watcher = FolderWatcher(paths: paths) {
            Task { @MainActor in model.scheduleRescan() }
        }
    }

    private func scheduleRescan() {
        rescanDebounce?.cancel()
        rescanDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.rescan()
        }
    }

    // MARK: - Loading

    func refreshSidebar() {
        guard let db else {
            tagCounts = []; smartViews = []; totalCount = 0; untaggedCount = 0
            return
        }
        do {
            tagCounts = try db.tagCounts()
            smartViews = try db.smartViews()
            totalCount = try db.documentCount()
            untaggedCount = try db.untaggedCount()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reload() {
        guard let db else {
            documents = []; groups = []; documentsByID = [:]; displayOrder = []
            return
        }
        var query = DocumentQuery()
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        query.search = trimmed.isEmpty ? nil : trimmed
        query.minRating = minRating

        var smartView: SmartView?
        switch sidebarSelection ?? .all {
        case .all: break
        case .untagged: query.untaggedOnly = true
        case .tag(let tag): query.requiredTags = [tag]
        case .smartView(let id):
            smartView = smartViews.first { $0.id == id }
            query.requiredTags = smartView?.requiredTags ?? []
        }

        do {
            var docs = try db.fetchDocuments(query)
            if !(sort == .relevance && query.search != nil) {
                docs.sort(by: sort.areInIncreasingOrder)
            }
            documents = docs
            documentsByID = Dictionary(docs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            groups = smartView.map { Self.makeGroups(docs, required: $0.requiredTags) } ?? []
            displayOrder = groups.isEmpty ? docs.map(\.id) : groups.flatMap { $0.documents.map(\.id) }
            let valid = Set(documentsByID.keys)
            if !selection.isSubset(of: valid) { selection = selection.intersection(valid) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Groups smart-view results by every tag that is not required.
    /// A PDF with several extra tags appears in each of those groups; PDFs without extra tags go to "Other".
    static func makeGroups(_ docs: [Document], required: [String]) -> [DocumentGroup] {
        let requiredSet = Set(required.map { $0.lowercased() })
        var buckets: [String: [Document]] = [:]
        var displayNames: [String: String] = [:]
        var other: [Document] = []

        for doc in docs {
            let extra = doc.tags.filter { !requiredSet.contains($0.lowercased()) }
            if extra.isEmpty {
                other.append(doc)
                continue
            }
            for tag in extra {
                let key = tag.lowercased()
                if displayNames[key] == nil { displayNames[key] = tag }
                buckets[key, default: []].append(doc)
            }
        }

        var result = buckets.keys
            .sorted { (displayNames[$0] ?? $0).localizedStandardCompare(displayNames[$1] ?? $1) == .orderedAscending }
            .map { DocumentGroup(id: "tag:" + $0, name: displayNames[$0] ?? $0, documents: buckets[$0] ?? [], isOther: false) }
        if !other.isEmpty {
            result.append(DocumentGroup(id: "other", name: "Other", documents: other, isOther: true))
        }
        return result
    }

    func toggleGroup(_ id: String) {
        if collapsedGroups.contains(id) { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) }
    }

    // MARK: - Selection

    func click(_ id: Int64) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            selectionAnchor = id
        } else if flags.contains(.shift),
                  let anchor = selectionAnchor,
                  let a = displayOrder.firstIndex(of: anchor),
                  let b = displayOrder.firstIndex(of: id) {
            selection.formUnion(displayOrder[min(a, b)...max(a, b)])
        } else {
            selection = [id]
            selectionAnchor = id
        }
    }

    func selectAll() {
        selection = Set(displayOrder)
    }

    /// Context-menu targets: the whole selection if the clicked item is part of it, otherwise just that item.
    func targets(for doc: Document) -> [Document] {
        if selection.contains(doc.id) { return selectedDocuments }
        selection = [doc.id]
        selectionAnchor = doc.id
        return [doc]
    }

    // MARK: - Actions

    func open(_ docs: [Document], with appPath: String? = nil) {
        ViewerService.open(docs.map(\.url), appPath: appPath ?? effectiveViewerPath)
    }

    func showQuickLook(_ docs: [Document]) {
        guard let first = docs.first else { return }
        quickLookItems = docs.map(\.url)
        quickLookURL = first.url
    }

    func reveal(_ docs: [Document]) {
        NSWorkspace.shared.activateFileViewerSelecting(docs.map(\.url))
    }

    func copyPaths(_ docs: [Document]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(docs.map(\.path).joined(separator: "\n"), forType: .string)
    }

    // MARK: - Tags (written to Finder tags, mirrored in the database)

    func addTags(_ tags: [String], to docs: [Document]) {
        let clean = Self.normalize(tags)
        guard !clean.isEmpty, !docs.isEmpty else { return }
        updateTags(of: docs) { current in
            var result = current
            for tag in clean where !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                result.append(tag)
            }
            return result
        }
    }

    func removeTags(_ tags: [String], from docs: [Document]) {
        let lower = Set(tags.map { $0.lowercased() })
        updateTags(of: docs) { $0.filter { !lower.contains($0.lowercased()) } }
    }

    func renameTag(_ oldName: String, to newName: String) {
        let newName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db, !newName.isEmpty, newName != oldName else { return }
        let docs = (try? db.fetchDocuments(DocumentQuery(requiredTags: [oldName]))) ?? []
        updateTags(of: docs) { current in
            var result: [String] = []
            for tag in current.map({ $0 == oldName ? newName : $0 })
            where !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                result.append(tag)
            }
            return result
        }
        for var view in smartViews where view.requiredTags.contains(oldName) {
            view.requiredTags = view.requiredTags.map { $0 == oldName ? newName : $0 }
            _ = try? db.saveSmartView(view)
        }
        try? db.renameStoredTag(oldName, to: newName)
        refreshSidebar()
        if sidebarSelection == .tag(oldName) { sidebarSelection = .tag(newName) } else { reload() }
    }

    /// Creates a tag from the sidebar. It stays listed even while no PDF has it.
    func createTag(_ name: String, addTo docs: [Document]) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let db, !trimmed.isEmpty else { return }
        // Reuse the existing spelling if the tag only differs in case.
        let resolved = allTagNames.first { $0.caseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
        do { try db.createTag(resolved) } catch { errorMessage = error.localizedDescription; return }
        if docs.isEmpty {
            refreshSidebar()
        } else {
            addTags([resolved], to: docs)
        }
    }

    /// Delete Tag: asks first if PDFs use the tag, otherwise deletes right away.
    func requestTagDeletion(_ tag: TagCount) {
        if tag.count == 0 { deleteTag(tag.name) } else { pendingTagDeletion = tag }
    }

    /// Removes the tag from every PDF (Finder tags), from the sidebar and from smart views.
    func deleteTag(_ name: String) {
        guard let db else { return }
        let docs = (try? db.fetchDocuments(DocumentQuery(requiredTags: [name]))) ?? []
        if !docs.isEmpty { removeTags([name], from: docs) }
        try? db.deleteStoredTag(name)

        for var view in smartViews where view.requiredTags.contains(name) {
            view.requiredTags.removeAll { $0 == name }
            if view.requiredTags.isEmpty {
                try? db.deleteSmartView(view.id)
            } else {
                _ = try? db.saveSmartView(view)
            }
        }
        refreshSidebar()
        if sidebarSelection == .tag(name) {
            sidebarSelection = .all
        } else if case .smartView(let id)? = sidebarSelection, !smartViews.contains(where: { $0.id == id }) {
            sidebarSelection = .all
        } else {
            reload()
        }
    }

    func handleDrop(_ urls: [URL], onTag tag: String) -> Bool {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        var docs = documents.filter { paths.contains($0.path) }
        if docs.contains(where: { selection.contains($0.id) }) { docs = selectedDocuments }
        guard !docs.isEmpty else { return false }
        addTags([tag], to: docs)
        return true
    }

    private func updateTags(of docs: [Document], transform: ([String]) -> [String]) {
        guard let db else { return }
        var failures: [String] = []
        for doc in docs {
            let current = FinderTags.read(doc.url)
            let updated = transform(current)
            do {
                if updated != current { try FinderTags.write(updated, to: doc.url) }
                try db.setTags(updated, for: doc.id)
            } catch {
                failures.append(doc.filename)
            }
        }
        if !failures.isEmpty {
            errorMessage = "Could not change the tags of:\n" + failures.prefix(10).joined(separator: "\n")
        }
        refreshSidebar()
        reload()
    }

    private static func normalize(_ tags: [String]) -> [String] {
        var result: [String] = []
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !result.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                result.append(trimmed)
            }
        }
        return result
    }

    // MARK: - Renaming

    /// Renames the file on disk (same folder, same extension).
    /// Returns nil on success, otherwise a message for the rename dialog.
    func rename(_ doc: Document, to newName: String) -> String? {
        guard let db else { return "No library is open." }
        var base = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = (doc.filename as NSString).pathExtension
        if !ext.isEmpty, base.lowercased().hasSuffix("." + ext.lowercased()) {
            base = String(base.dropLast(ext.count + 1))
        }
        guard !base.isEmpty else { return "Please enter a name." }
        guard !base.contains("/"), !base.contains(":"), !base.hasPrefix(".") else {
            return "A file name can't contain “/” or “:” and can't start with a dot."
        }

        let newFilename = ext.isEmpty ? base : base + "." + ext
        guard newFilename != doc.filename else { return nil }
        let destination = doc.url.deletingLastPathComponent().appendingPathComponent(newFilename)
        let isCaseOnlyChange = destination.path.lowercased() == doc.path.lowercased()
        if !isCaseOnlyChange && FileManager.default.fileExists(atPath: destination.path) {
            return "A file named “\(newFilename)” already exists in this folder."
        }

        do {
            try FileManager.default.moveItem(at: doc.url, to: destination)
            try db.rename(id: doc.id, path: destination.standardizedFileURL.path, filename: newFilename)
        } catch {
            return "Could not rename the file: \(error.localizedDescription)"
        }
        reload()
        return nil
    }

    // MARK: - Edit info (title, author, year)

    /// Saves the "Edit Info" dialog. Title and author are written into the PDF file (only if they
    /// changed); the year is stored in the library. Returns nil on success, otherwise a message.
    func saveInfo(for doc: Document, title: String, author: String, year: Int?) async -> String? {
        guard let db else { return "No library is open." }
        let newTitle = Self.nonEmpty(title)
        let newAuthor = Self.nonEmpty(author)

        // The dialog starts with the displayed title (which may be the file name), so only
        // a real change counts.
        let titleChanged = (newTitle ?? "") != doc.displayTitle && !(newTitle == nil && doc.title == nil)
        let authorChanged = newAuthor != doc.author
        var fileKey = doc.fileKey

        if titleChanged || authorChanged {
            let url = doc.url
            let titleToWrite = titleChanged ? newTitle : doc.title
            let authorToWrite = authorChanged ? newAuthor : doc.author
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try PDFMetadataWriter.write(title: titleToWrite, author: authorToWrite, to: url)
                }.value
                try db.updateAfterMetadataWrite(id: doc.id, oldFileKey: doc.fileKey, result: result,
                                                title: titleToWrite, author: authorToWrite)
                fileKey = result.fileKey
            } catch {
                return "Couldn't save the info into the PDF: \(error.localizedDescription)"
            }
        }

        if year != doc.year {
            do { try db.setYear(year, fileKey: fileKey) } catch { return error.localizedDescription }
        }
        reload()
        return nil
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - ISBN / DOI

    /// Saves an ISBN typed in the detail panel. Empty clears it. Returns false if invalid.
    @discardableResult
    func setISBN(_ text: String, for doc: Document) -> Bool {
        guard let db else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = ""
        if !trimmed.isEmpty {
            guard let isbn = IdentifierExtractor.normalizeISBN(trimmed) else {
                errorMessage = "“\(trimmed)” is not a valid ISBN. Please check the digits — the last one is a check digit."
                return false
            }
            value = isbn
        }
        do { try db.setISBN(value, fileKey: doc.fileKey) } catch { errorMessage = error.localizedDescription; return false }
        reload()
        return true
    }

    /// Saves a DOI typed in the detail panel (a doi.org link is accepted too). Empty clears it.
    @discardableResult
    func setDOI(_ text: String, for doc: Document) -> Bool {
        guard let db else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = ""
        if !trimmed.isEmpty {
            guard let doi = IdentifierExtractor.normalizeDOI(trimmed) else {
                errorMessage = "“\(trimmed)” doesn't look like a DOI. A DOI starts with “10.”, e.g. 10.1038/nature12373."
                return false
            }
            value = doi
        }
        do { try db.setDOI(value, fileKey: doc.fileKey) } catch { errorMessage = error.localizedDescription; return false }
        reload()
        return true
    }

    /// Runs detection again for one PDF; found values replace the current ones.
    func redetectIdentifiers(for doc: Document) {
        guard let db else { return }
        let url = doc.url
        let fileKey = doc.fileKey
        let model = self
        Task.detached(priority: .userInitiated) {
            let ids = IdentifierExtractor.extract(from: url)
            try? db.replaceIdentifiers(ids, fileKey: fileKey)
            await model.reload()
        }
    }

    // MARK: - Deleting

    /// Asks for confirmation (see ContentView) before anything is deleted.
    func requestTrash(_ docs: [Document]) {
        guard !docs.isEmpty else { return }
        pendingTrash = docs
    }

    /// Moves the files to the macOS Trash, so they can be put back from Finder.
    /// Rating and cover choice stay in the database (keyed by content), so they return if the file does.
    func trash(_ docs: [Document]) {
        var trashed: [Int64] = []
        var failures: [String] = []
        for doc in docs {
            do {
                try FileManager.default.trashItem(at: doc.url, resultingItemURL: nil)
                trashed.append(doc.id)
            } catch {
                failures.append("\(doc.filename): \(error.localizedDescription)")
            }
        }
        if !trashed.isEmpty {
            do { try db?.delete(ids: trashed) } catch { errorMessage = error.localizedDescription }
            selection.subtract(trashed)
        }
        if !failures.isEmpty {
            errorMessage = "Some PDFs could not be moved to the Trash:\n" + failures.prefix(10).joined(separator: "\n")
        }
        refreshSidebar()
        reload()
    }

    // MARK: - Dropping new PDFs onto a view

    /// Where dropped PDFs go: the folder that contains most of the PDFs currently shown,
    /// or the library's first folder if the view is empty.
    var dropDestinationFolder: String? {
        let fileManager = FileManager.default
        var counts: [String: Int] = [:]
        for doc in documents {
            counts[(doc.path as NSString).deletingLastPathComponent, default: 0] += 1
        }
        let ranked = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        if let best = ranked.first(where: { fileManager.fileExists(atPath: $0.key) }) { return best.key }
        return currentLibrary?.folders.first { fileManager.fileExists(atPath: $0) }
    }

    /// Tags dropped PDFs receive: the view's own tag(s) plus every tag all shown PDFs share.
    var dropTags: [String] {
        var base: [String] = []
        switch sidebarSelection ?? .all {
        case .tag(let tag): base = [tag]
        case .smartView(let id): base = smartViews.first { $0.id == id }?.requiredTags ?? []
        case .all, .untagged: break
        }
        guard let first = documents.first else { return base }
        let shared = first.tags.filter { tag in documents.allSatisfy { $0.tags.contains(tag) } }
        return Scanner.mergeTags(base, shared)
    }

    /// "Studies/Math/Linear Algebra" instead of the full path.
    func libraryRelativeName(of folder: String) -> String {
        for root in currentLibrary?.folders ?? [] where folder == root || folder.hasPrefix(root + "/") {
            let rootName = (root as NSString).lastPathComponent
            return folder == root ? rootName : rootName + "/" + String(folder.dropFirst(root.count + 1))
        }
        return folder
    }

    /// PDFs among `urls` that are not in the library yet.
    func newPDFs(in urls: [URL]) -> [URL] {
        let known = Set(((try? db?.existingFiles()) ?? [:]).keys)
        return urls.map(\.standardizedFileURL).filter {
            $0.pathExtension.caseInsensitiveCompare("pdf") == .orderedSame && !known.contains($0.path)
        }
    }

    /// New PDFs in the drag that is currently hovering over the window (for the drop banner).
    /// Dragging covers within the app yields nothing, so the banner doesn't appear for those.
    func newPDFsInCurrentDrag() -> [URL] {
        let pasteboard = NSPasteboard(name: .drag)
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return newPDFs(in: urls)
    }

    /// Moves dropped PDFs into the library (⌥ held = copy) and tags them.
    func importDroppedFiles(_ urls: [URL]) -> Bool {
        let files = newPDFs(in: urls)
        guard !files.isEmpty else { return false }
        guard let library = currentLibrary, let destination = dropDestinationFolder else {
            errorMessage = "This library has no folder yet. Add one with Edit Library…"
            return false
        }
        let tags = dropTags
        let copy = NSEvent.modifierFlags.contains(.option)
        let roots = library.folders
        let model = self
        scanStatus = (copy ? "Copying " : "Moving ") + "\(files.count) PDF" + (files.count == 1 ? "…" : "s…")

        Task.detached(priority: .userInitiated) {
            let result = FileImporter.importFiles(files, into: destination, libraryRoots: roots, tags: tags, copy: copy)
            await model.finishImport(result)
        }
        return true
    }

    private func finishImport(_ result: FileImporter.Result) {
        pendingSelectionPaths = Set(result.imported)
        if !result.failures.isEmpty {
            errorMessage = "Some PDFs could not be added:\n" + result.failures.prefix(10).joined(separator: "\n")
        }
        rescan()
    }

    // MARK: - Rating & cover

    func setRating(_ rating: Int, for docs: [Document]) {
        guard let db, !docs.isEmpty else { return }
        do { try db.setRating(rating, fileKeys: docs.map(\.fileKey)) } catch { errorMessage = error.localizedDescription }
        reload()
    }

    func setCoverPage(_ page: Int, for doc: Document) {
        guard let db else { return }
        do { try db.setCoverPage(page, fileKey: doc.fileKey) } catch { errorMessage = error.localizedDescription }
        reload()
    }

    // MARK: - Smart views

    func saveSmartView(_ view: SmartView) {
        guard let db else { return }
        var view = view
        if view.name.trimmingCharacters(in: .whitespaces).isEmpty {
            view.name = view.requiredTags.joined(separator: " + ")
        }
        do {
            let id = try db.saveSmartView(view)
            refreshSidebar()
            if sidebarSelection == .smartView(id) { reload() } else { sidebarSelection = .smartView(id) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSmartView(_ id: Int64) {
        guard let db else { return }
        try? db.deleteSmartView(id)
        refreshSidebar()
        if sidebarSelection == .smartView(id) { sidebarSelection = .all }
    }

    func matchCount(for tags: [String]) -> Int {
        guard let db, !tags.isEmpty else { return 0 }
        return (try? db.fetchDocuments(DocumentQuery(requiredTags: tags)).count) ?? 0
    }

    // MARK: - Keyboard

    /// Finder-like single-key shortcuts in the main window (ignored while typing in a text field):
    /// Space = Quick Look, Return = open, 0–5 = rating, T = edit tags.
    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard activeSheet == nil, let mainWindow, event.window === mainWindow else { return false }
        if mainWindow.firstResponder is NSText { return false }

        let docs = selectedDocuments
        // ⌘⌫ = Move to Trash (like Finder)
        if event.keyCode == 51,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            guard !docs.isEmpty else { return false }
            requestTrash(docs)
            return true
        }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }

        switch event.keyCode {
        case 49: // Space
            if quickLookURL != nil { quickLookURL = nil; return true }
            guard !docs.isEmpty else { return false }
            showQuickLook(docs)
            return true
        case 36, 76: // Return, Enter
            guard !docs.isEmpty else { return false }
            open(docs)
            return true
        default:
            break
        }

        guard !docs.isEmpty, let characters = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if let digit = Int(characters), (0...5).contains(digit) {
            setRating(digit, for: docs)
            return true
        }
        if characters == "t" {
            activeSheet = .tagEditor
            return true
        }
        return false
    }
}
