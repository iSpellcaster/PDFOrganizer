import Foundation

/// Result of an online lookup by DOI or ISBN.
struct LookedUpInfo: Sendable {
    var title: String?
    var authors: [String] = []
    var year: Int?
    var source: String

    var isEmpty: Bool { title == nil && authors.isEmpty && year == nil }
}

/// Looks up title, authors and publication year online. Free services, no API keys:
/// - DOI: doi.org content negotiation (CSL JSON), works for Crossref, DataCite and other registries
/// - ISBN: Open Library, with the Deutsche Nationalbibliothek (DNB) filling gaps (good for German books)
enum MetadataLookup {
    struct LookupError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Tries the DOI first (most precise), then the ISBN.
    static func lookup(isbn: String?, doi: String?) async throws -> LookedUpInfo {
        var problems: [String] = []

        if let doi {
            do {
                if let info = try await lookup(doi: doi) { return info }
                problems.append("No data found for the DOI \(doi).")
            } catch {
                problems.append("DOI lookup failed: \(error.localizedDescription)")
            }
        }

        if let isbn {
            var result: LookedUpInfo?
            var failures: [String] = []
            do {
                result = try await lookupOpenLibrary(isbn: isbn)
            } catch {
                failures.append("Open Library: \(error.localizedDescription)")
            }
            // Ask the DNB if Open Library had nothing or left fields empty.
            if result == nil || result?.authors.isEmpty == true || result?.year == nil || result?.title == nil {
                do {
                    if let dnb = try await lookupDNB(isbn: isbn) {
                        result = merge(result, dnb)
                    }
                } catch {
                    failures.append("Deutsche Nationalbibliothek: \(error.localizedDescription)")
                }
            }
            if let result, !result.isEmpty { return result }
            problems.append(failures.isEmpty
                ? "No data found for the ISBN \(isbn) at Open Library or the Deutsche Nationalbibliothek."
                : "ISBN lookup failed. " + failures.joined(separator: " "))
        }

        throw LookupError(message: problems.isEmpty ? "No ISBN or DOI to look up." : problems.joined(separator: "\n"))
    }

    private static func merge(_ primary: LookedUpInfo?, _ secondary: LookedUpInfo) -> LookedUpInfo {
        guard var merged = primary else { return secondary }
        var used = false
        if merged.title == nil, secondary.title != nil { merged.title = secondary.title; used = true }
        if merged.authors.isEmpty, !secondary.authors.isEmpty { merged.authors = secondary.authors; used = true }
        if merged.year == nil, secondary.year != nil { merged.year = secondary.year; used = true }
        if used { merged.source += " and " + secondary.source }
        return merged
    }

    // MARK: - DOI (doi.org, CSL JSON)

    static func lookup(doi: String) async throws -> LookedUpInfo? {
        guard let encoded = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://doi.org/" + encoded),
              let data = try await get(url, accept: "application/vnd.citationstyles.csl+json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let info = parseCSL(json)
        return info.isEmpty ? nil : info
    }

    static func parseCSL(_ json: [String: Any]) -> LookedUpInfo {
        var info = LookedUpInfo(source: "doi.org")
        if let title = firstString(json["title"]) {
            info.title = combine(title: title, subtitle: firstString(json["subtitle"]))
        }
        info.authors = cslNames(json["author"])
        if info.authors.isEmpty {
            info.authors = cslNames(json["editor"]).map { "\($0) (Ed.)" }
        }
        for key in ["issued", "published-print", "published-online", "published", "created"] {
            if let year = cslYear(json[key]) {
                info.year = year
                break
            }
        }
        return info
    }

    private static func cslNames(_ value: Any?) -> [String] {
        guard let people = value as? [[String: Any]] else { return [] }
        return people.compactMap { person in
            if let literal = person["literal"] as? String { return clean(literal) }
            if let name = person["name"] as? String { return clean(name) }
            let given = (person["given"] as? String).map(clean) ?? ""
            let family = (person["family"] as? String).map(clean) ?? ""
            let full = [given, family].filter { !$0.isEmpty }.joined(separator: " ")
            return full.isEmpty ? nil : full
        }
    }

    private static func cslYear(_ value: Any?) -> Int? {
        guard let date = value as? [String: Any],
              let parts = date["date-parts"] as? [[Any]],
              let first = parts.first?.first else { return nil }
        if let year = first as? Int { return year }
        if let text = first as? String { return Int(text) }
        return nil
    }

    // MARK: - ISBN: Open Library

    static func lookupOpenLibrary(isbn: String) async throws -> LookedUpInfo? {
        guard let url = URL(string: "https://openlibrary.org/api/books?bibkeys=ISBN:\(isbn)&jscmd=data&format=json"),
              let data = try await get(url, accept: "application/json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let book = json["ISBN:\(isbn)"] as? [String: Any] else { return nil }
        let info = parseOpenLibrary(book)
        return info.isEmpty ? nil : info
    }

    static func parseOpenLibrary(_ book: [String: Any]) -> LookedUpInfo {
        var info = LookedUpInfo(source: "Open Library")
        if let title = book["title"] as? String {
            info.title = combine(title: title, subtitle: book["subtitle"] as? String)
        }
        info.authors = (book["authors"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String).map(clean) }
        info.year = (book["publish_date"] as? String).flatMap(firstYear)
        return info
    }

    // MARK: - ISBN: Deutsche Nationalbibliothek (SRU, Dublin Core)

    static func lookupDNB(isbn: String) async throws -> LookedUpInfo? {
        let address = "https://services.dnb.de/sru/dnb?version=1.1&operation=searchRetrieve"
            + "&query=num%3D\(isbn)&recordSchema=oai_dc&maximumRecords=1"
        guard let url = URL(string: address),
              let data = try await get(url, accept: "application/xml") else { return nil }
        let info = parseDNB(data)
        return info.isEmpty ? nil : info
    }

    static func parseDNB(_ data: Data) -> LookedUpInfo {
        let collector = DublinCoreCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()

        var info = LookedUpInfo(source: "Deutsche Nationalbibliothek")
        if let rawTitle = collector.values["title"]?.first {
            // "Titel : Untertitel / Autor" → "Titel: Untertitel"
            let main = rawTitle.components(separatedBy: " / ").first ?? rawTitle
            info.title = clean(main.replacingOccurrences(of: " : ", with: ": "))
        }
        info.authors = (collector.values["creator"] ?? []).map(dnbName).filter { !$0.isEmpty }
        info.year = collector.values["date"]?.lazy.compactMap(firstYear).first
        return info
    }

    /// "Kafka, Franz [Verfasser]" → "Franz Kafka"
    private static func dnbName(_ raw: String) -> String {
        let withoutRole = raw.replacingOccurrences(of: #"\s*\[[^\]]*\]"#, with: "", options: .regularExpression)
        let parts = withoutRole.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
            return clean(parts[1] + " " + parts[0])
        }
        return clean(withoutRole)
    }

    private final class DublinCoreCollector: NSObject, XMLParserDelegate {
        var values: [String: [String]] = [:]
        private var current: String?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName.hasPrefix("dc:") {
                current = String(elementName.dropFirst(3))
                text = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if current != nil { text += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            if let name = current, elementName == "dc:" + name {
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { values[name, default: []].append(value) }
                current = nil
            }
        }
    }

    // MARK: - Helpers

    private static func get(_ url: URL, accept: String) async throws -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("PDFOrganizer/0.1 (macOS; personal library app)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else {
            throw LookupError(message: "The server answered with status \(http.statusCode).")
        }
        return data
    }

    private static func firstString(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let list = value as? [String] { return list.first { !$0.isEmpty } }
        return nil
    }

    private static func combine(title: String, subtitle: String?) -> String {
        let main = clean(title)
        guard let subtitle = subtitle.map(clean), !subtitle.isEmpty,
              !main.localizedCaseInsensitiveContains(subtitle) else { return main }
        return main + ": " + subtitle
    }

    /// Removes markup like <i>…</i> (Crossref titles) and collapses whitespace.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// First plausible year in a date text, e.g. "March 2004" → 2004.
    static func firstYear(_ text: String) -> Int? {
        guard let range = text.range(of: #"(1[5-9]|20)\d{2}"#, options: .regularExpression) else { return nil }
        return Int(text[range])
    }
}
