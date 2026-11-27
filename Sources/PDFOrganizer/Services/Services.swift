import AppKit
import CoreServices
import PDFKit
import UniformTypeIdentifiers

// MARK: - Finder tags

/// Finder tags are the source of truth for tags: they travel with the file and show up in Finder and Spotlight.
enum FinderTags {
    static func read(_ url: URL) -> [String] {
        (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
    }

    static func write(_ tags: [String], to url: URL) throws {
        try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
    }
}

// MARK: - Covers

/// NSImage isn't marked Sendable, but our thumbnails are never mutated after rendering,
/// so it is safe to hand them from the render queue to the UI.
struct RenderedImage: @unchecked Sendable {
    let image: NSImage
}

/// Renders cover thumbnails on a background queue and caches them in memory and on disk.
final class CoverCache: @unchecked Sendable {
    static let shared = CoverCache()

    private let memory = NSCache<NSString, NSImage>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init() {
        memory.countLimit = 600
    }

    func cover(for url: URL, fileKey: String, page: Int) async -> RenderedImage? {
        let key = "\(fileKey)_\(page)"
        if let cached = memory.object(forKey: key as NSString) { return RenderedImage(image: cached) }
        return await withCheckedContinuation { continuation in
            queue.addOperation {
                let image = self.loadOrRender(url: url, key: key, page: page)
                if let image { self.memory.setObject(image, forKey: key as NSString) }
                continuation.resume(returning: image.map(RenderedImage.init))
            }
        }
    }

    private func loadOrRender(url: URL, key: String, page: Int) -> NSImage? {
        let file = AppPaths.covers.appendingPathComponent(key + ".jpg")
        if let image = NSImage(contentsOf: file) { return image }
        return autoreleasepool {
            guard let pdf = PDFDocument(url: url), pdf.pageCount > 0,
                  let pdfPage = pdf.page(at: min(max(page, 0), pdf.pageCount - 1)) else { return nil }
            let image = Self.renderThumbnail(page: pdfPage, width: 420)
            if let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff),
               let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                try? jpeg.write(to: file)
            }
            return image
        }
    }

    static func renderThumbnail(page: PDFPage, width: CGFloat) -> NSImage {
        var size = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        let aspect = size.height / max(size.width, 1)
        return page.thumbnail(of: NSSize(width: width, height: (width * aspect).rounded()), for: .cropBox)
    }

    func clear() {
        memory.removeAllObjects()
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.covers, includingPropertiesForKeys: nil)) ?? []
        for file in files { try? FileManager.default.removeItem(at: file) }
    }
}

// MARK: - PDF viewer

enum ViewerService {
    /// All installed apps that can open PDFs, sorted by name.
    static func pdfApps() -> [URL] {
        var seen = Set<String>()
        let ownPath = Bundle.main.bundleURL.path
        return NSWorkspace.shared.urlsForApplications(toOpen: UTType.pdf)
            .filter { $0.path != ownPath && seen.insert($0.path).inserted }
            .sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
    }

    static func systemDefaultApp() -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: UTType.pdf)
    }

    static func name(of appURL: URL) -> String {
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func open(_ urls: [URL], appPath: String?) {
        guard !urls.isEmpty else { return }
        if let appPath, !appPath.isEmpty, FileManager.default.fileExists(atPath: appPath) {
            NSWorkspace.shared.open(urls, withApplicationAt: URL(fileURLWithPath: appPath),
                                    configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        } else {
            for url in urls { NSWorkspace.shared.open(url) }
        }
    }
}

// MARK: - Folder watching

/// Watches folders with FSEvents (including Finder-tag changes) and calls back on the main queue.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init(paths: [String], onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.5, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
