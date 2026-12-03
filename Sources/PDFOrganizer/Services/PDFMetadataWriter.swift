import Foundation
import PDFKit

/// Writes Title and Author into a PDF's document info (the fields Preview and other apps show).
///
/// PDFKit can only save by rewriting the whole file, so this is done carefully:
/// the new version goes to a temporary file, is checked (opens, same page count),
/// and only then replaces the original. Finder tags are kept.
enum PDFMetadataWriter {
    struct Result: Sendable {
        let fileKey: String
        let fileSize: Int64
        let modifiedAt: Double
    }

    struct WriteError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// `nil` removes the field from the PDF.
    static func write(title: String?, author: String?, to url: URL) throws -> Result {
        let fileManager = FileManager.default
        guard let pdf = PDFDocument(url: url) else {
            throw WriteError(message: "The PDF could not be opened.")
        }
        guard !pdf.isEncrypted else {
            throw WriteError(message: "This PDF is password-protected or encrypted, so its info can't be changed.")
        }
        let pageCount = pdf.pageCount

        var attributes = pdf.documentAttributes ?? [:]
        attributes[AnyHashable(PDFDocumentAttribute.titleAttribute)] = title
        attributes[AnyHashable(PDFDocumentAttribute.authorAttribute)] = author
        attributes[AnyHashable(PDFDocumentAttribute.modificationDateAttribute)] = Date()
        pdf.documentAttributes = attributes

        let tagsBefore = FinderTags.read(url)

        // Temporary file on the same volume, so the final replace is a quick rename.
        let tempDirectory = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                appropriateFor: url, create: true)
        defer { try? fileManager.removeItem(at: tempDirectory) }
        let tempURL = tempDirectory.appendingPathComponent(url.lastPathComponent)

        guard pdf.write(to: tempURL) else {
            throw WriteError(message: "The PDF could not be saved.")
        }
        guard let check = PDFDocument(url: tempURL), check.pageCount == pageCount else {
            throw WriteError(message: "The saved PDF didn't pass the check, so the original was left unchanged.")
        }

        _ = try fileManager.replaceItemAt(url, withItemAt: tempURL)

        if Set(FinderTags.read(url)) != Set(tagsBefore) {
            try? FinderTags.write(tagsBefore, to: url)
        }

        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values.fileSize ?? 0)
        return Result(
            fileKey: Scanner.fileKey(url: url, size: size),
            fileSize: size,
            modifiedAt: values.contentModificationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        )
    }
}
