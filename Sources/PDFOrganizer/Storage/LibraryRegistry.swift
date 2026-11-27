import Foundation

enum AppPaths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("PDFOrganizer", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let covers: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("PDFOrganizer/Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static var registry: URL { support.appendingPathComponent("libraries.json") }

    static func database(for id: UUID) -> URL {
        support.appendingPathComponent("\(id.uuidString).sqlite")
    }
}

/// The list of libraries is a small JSON file; each library has its own SQLite database.
enum LibraryRegistry {
    static func load() -> [Library] {
        guard let data = try? Data(contentsOf: AppPaths.registry),
              let libraries = try? JSONDecoder().decode([Library].self, from: data) else { return [] }
        return libraries
    }

    static func save(_ libraries: [Library]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(libraries).write(to: AppPaths.registry, options: .atomic)
    }

    static func deleteDatabase(for id: UUID) {
        let path = AppPaths.database(for: id).path
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }
}
