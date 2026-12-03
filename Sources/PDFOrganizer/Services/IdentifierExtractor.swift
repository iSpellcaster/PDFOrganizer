import Foundation
import PDFKit

struct PDFIdentifiers: Sendable, Equatable {
    var isbn: String?
    var doi: String?
}

/// Finds a book's ISBN and a paper's DOI in a PDF, without any network access.
///
/// Sources, in order of trust:
/// 1. Embedded metadata: XMP packets (e.g. `prism:doi`, `prism:isbn`, `dc:identifier`) and the
///    document info "Subject"/"Keywords".
/// 2. Page text. DOIs: first 3 pages only (the reference list at the end is full of other DOIs).
///    ISBNs: first 12 pages (copyright page) and last 3 pages (back cover).
///
/// ISBNs are validated with their check digit and normalized to ISBN-13 (digits only).
enum IdentifierExtractor {

    // MARK: - Entry point

    static func extract(from url: URL) -> PDFIdentifiers {
        var result = PDFIdentifiers()
        let pdf = PDFDocument(url: url)

        // 1. Metadata
        var metadata: [String] = xmpPackets(of: url)
        if let attributes = pdf?.documentAttributes {
            if let subject = attributes[PDFDocumentAttribute.subjectAttribute] as? String { metadata.append(subject) }
            if let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] as? [String] {
                metadata.append(keywords.joined(separator: " "))
            } else if let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] as? String {
                metadata.append(keywords)
            }
        }
        let metadataText = metadata.joined(separator: "\n")
        result.doi = bestDOI(inPages: [metadataText])
        result.isbn = bestISBN(in: metadataText)

        // 2. Page text
        guard let pdf, !pdf.isLocked, pdf.pageCount > 0 else { return result }
        let pageCount = pdf.pageCount
        var cache: [Int: String] = [:]
        func pageText(_ index: Int) -> String {
            if let cached = cache[index] { return cached }
            let text: String = autoreleasepool { pdf.page(at: index)?.string ?? "" }
            cache[index] = text
            return text
        }

        if result.doi == nil {
            result.doi = bestDOI(inPages: (0..<min(3, pageCount)).map(pageText))
        }
        if result.isbn == nil {
            let front = Array(0..<min(12, pageCount))
            let back = Array(max(pageCount - 3, front.count)..<pageCount)
            result.isbn = bestISBN(in: (front + back).map(pageText).joined(separator: "\n"))
        }
        return result
    }

    // MARK: - DOI

    private static let doiPattern = try! NSRegularExpression(pattern: #"\b(10\.\d{4,9}/[^\s"<>]+)"#)

    /// Picks the most likely DOI of the document itself: favours page 1, DOIs labelled "doi"
    /// and DOIs that repeat (journals print the article DOI in headers or footers).
    static func bestDOI(inPages pages: [String]) -> String? {
        var scores: [String: Int] = [:]
        var firstSpelling: [String: String] = [:]
        var order: [String] = []

        for (pageIndex, page) in pages.enumerated() {
            let ns = page as NSString
            for match in doiPattern.matches(in: page, range: NSRange(location: 0, length: ns.length)) {
                guard let doi = normalizeDOI(ns.substring(with: match.range(at: 1))) else { continue }
                let key = doi.lowercased()
                if firstSpelling[key] == nil {
                    firstSpelling[key] = doi
                    order.append(key)
                }
                var score = 1
                if pageIndex == 0 { score += 2 }
                let labelStart = max(0, match.range.location - 12)
                let label = ns.substring(with: NSRange(location: labelStart, length: match.range.location - labelStart)).lowercased()
                if label.contains("doi") { score += 3 }
                scores[key, default: 0] += score
            }
        }
        guard let best = order.max(by: { (scores[$0] ?? 0) < (scores[$1] ?? 0) }) else { return nil }
        return firstSpelling[best]
    }

    /// Cleans a DOI found in text or typed by the user. Returns nil if it isn't a plausible DOI.
    static func normalizeDOI(_ raw: String) -> String? {
        var doi = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi.org/", "doi:", "doi "] {
            if doi.lowercased().hasPrefix(prefix) {
                doi = String(doi.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        // Trailing punctuation from the surrounding sentence.
        let trailing = Set(".,;:'\"’”]}>")
        while let last = doi.last {
            if trailing.contains(last) {
                doi.removeLast()
            } else if last == ")" && doi.filter({ $0 == "(" }).count < doi.filter({ $0 == ")" }).count {
                doi.removeLast()
            } else {
                break
            }
        }
        guard doi.count <= 200,
              doi.range(of: #"^10\.\d{4,9}/\S+$"#, options: .regularExpression) != nil else { return nil }
        return doi
    }

    // MARK: - ISBN

    private static let dash = #"[\s\x{2010}-\x{2015}\-]"#

    /// "ISBN 978-3-16-148410-0", "ISBN-13: …", "e-ISBN …", "ISBN 3-16-148410-X", XMP "<prism:isbn>…".
    private static let labeledISBNPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:e-?)?isbn(?:[\s-]*1[03])?[^0-9a-z]{0,12}([0-9][0-9\s\x{2010}-\x{2015}\-]{8,20}[0-9xX])"#)

    /// Unlabelled ISBN-13 such as "978-3-16-148410-0" (used only if no labelled ISBN exists).
    private static let bareISBN13Pattern = try! NSRegularExpression(
        pattern: #"(?<![0-9])(97[89](?:"# + dash + #"?[0-9]){10})(?![0-9])"#)

    /// Picks the most likely ISBN. Labelled ISBNs win over bare numbers; when a book lists several
    /// editions, the one marked as eBook/PDF is preferred.
    static func bestISBN(in text: String) -> String? {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var candidates: [(isbn: String, score: Int)] = []

        for match in labeledISBNPattern.matches(in: text, range: fullRange) {
            if let isbn = normalizeISBN(ns.substring(with: match.range(at: 1))) {
                candidates.append((isbn, 10 + contextBonus(ns, match.range)))
            }
        }
        if candidates.isEmpty {
            for match in bareISBN13Pattern.matches(in: text, range: fullRange) {
                if let isbn = normalizeISBN(ns.substring(with: match.range(at: 1))) {
                    candidates.append((isbn, 1 + contextBonus(ns, match.range)))
                }
            }
        }
        return candidates.max(by: { $0.score < $1.score })?.isbn
    }

    /// Edition hints ("eBook", "Hardcover", …) on the same line as the ISBN, at most 40 characters away.
    private static func contextBonus(_ text: NSString, _ range: NSRange) -> Int {
        var start = max(0, range.location - 40)
        var end = min(text.length, range.location + range.length + 40)
        let before = text.range(of: "\n", options: .backwards,
                                range: NSRange(location: start, length: range.location - start))
        if before.location != NSNotFound { start = before.location + 1 }
        let afterStart = range.location + range.length
        let after = text.range(of: "\n", options: [], range: NSRange(location: afterStart, length: end - afterStart))
        if after.location != NSNotFound { end = after.location }
        let context = text.substring(with: NSRange(location: start, length: end - start)).lowercased()
        let digital = ["ebook", "e-book", "pdf", "e-isbn", "eisbn", "epub", "online", "electronic", "digital"]
        let print = ["hardcover", "hardback", "paperback", "softcover", "pbk", "hbk", "gebunden", "broschiert", "kartoniert"]
        var bonus = 0
        if digital.contains(where: { context.contains($0) }) { bonus += 3 }
        if print.contains(where: { context.contains($0) }) { bonus -= 1 }
        return bonus
    }

    /// Accepts ISBN-10 or ISBN-13 in any formatting; returns a valid ISBN-13 (digits only) or nil.
    static func normalizeISBN(_ raw: String) -> String? {
        let compact = String(raw.uppercased().filter { ("0"..."9").contains($0) || $0 == "X" })
        if compact.count >= 13 {
            let candidate = String(compact.prefix(13))
            if (candidate.hasPrefix("978") || candidate.hasPrefix("979")) && isValidISBN13(candidate) {
                return candidate
            }
        }
        if compact.count >= 10 {
            let candidate = String(compact.prefix(10))
            if isValidISBN10(candidate) { return isbn13(fromISBN10: candidate) }
        }
        return nil
    }

    static func isValidISBN13(_ isbn: String) -> Bool {
        let digits = isbn.compactMap { $0.isASCII ? $0.wholeNumberValue : nil }
        guard digits.count == 13, isbn.count == 13, Set(digits).count > 1 else { return false }
        let sum = digits.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) }
        return sum % 10 == 0
    }

    static func isValidISBN10(_ isbn: String) -> Bool {
        let characters = Array(isbn)
        guard characters.count == 10 else { return false }
        var sum = 0
        var values: [Int] = []
        for (index, character) in characters.enumerated() {
            let value: Int
            if character.isASCII, let digit = character.wholeNumberValue {
                value = digit
            } else if character == "X" && index == 9 {
                value = 10
            } else {
                return false
            }
            values.append(value)
            sum += value * (10 - index)
        }
        return sum % 11 == 0 && Set(values).count > 1
    }

    static func isbn13(fromISBN10 isbn10: String) -> String {
        let core = "978" + isbn10.prefix(9)
        let digits = core.compactMap { $0.wholeNumberValue }
        let sum = digits.enumerated().reduce(0) { $0 + $1.element * ($1.offset % 2 == 0 ? 1 : 3) }
        return core + String((10 - sum % 10) % 10)
    }

    // MARK: - XMP

    /// Returns the uncompressed XMP packets in the file (document metadata, sometimes images).
    private static func xmpPackets(of url: URL, limit: Int = 8) -> [String] {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        let open = Data("<x:xmpmeta".utf8)
        let close = Data("</x:xmpmeta>".utf8)
        var packets: [String] = []
        var searchStart = data.startIndex
        while packets.count < limit,
              let start = data.range(of: open, in: searchStart..<data.endIndex) {
            let upper = min(data.endIndex, start.lowerBound + 512_000)
            guard let end = data.range(of: close, in: start.lowerBound..<upper) else { break }
            packets.append(String(decoding: data[start.lowerBound..<end.upperBound], as: UTF8.self))
            searchStart = end.upperBound
        }
        return packets
    }
}
