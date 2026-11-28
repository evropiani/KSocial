import Foundation

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case csv
    case json
    case txt

    var id: String { rawValue }
    var fileExtension: String { rawValue }

    var title: String {
        switch self {
        case .csv: return "CSV (spreadsheet)"
        case .json: return "JSON"
        case .txt: return "Text (@usernames)"
        }
    }
}

/** Lists written out as files to share or keep. */
enum Exporter {
    static func data(_ users: [SocialUser], platform: Platform, format: ExportFormat) -> Data {
        switch format {
        case .csv: return Data(csv(users, platform: platform).utf8)
        case .json: return json(users, platform: platform)
        case .txt: return Data(text(users).utf8)
        }
    }

    static func csv(_ users: [SocialUser], platform: Platform) -> String {
        var lines = ["username,display_name,user_id,profile_url,verified,private"]
        for u in users {
            let fields = [
                u.username,
                u.displayName,
                u.id.hasPrefix("u:") ? "" : u.id,
                platform.profileURL(for: u)?.absoluteString ?? "",
                u.isVerified ? "yes" : "no",
                u.isPrivate ? "yes" : "no",
            ]
            lines.append(fields.map(csvField).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /** RFC 4180: quote a field holding a comma, quote or line break, and double its quotes. */
    static func csvField(_ s: String) -> String {
        // A leading =, +, - or @ makes spreadsheets run the cell as a formula.
        var value = s
        if let first = value.first, "=+-@".contains(first) { value = "'" + value }
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func json(_ users: [SocialUser], platform: Platform) -> Data {
        let rows: [JSON] = users.map { u in
            var o: [String: JSON] = [
                "username": .string(u.username),
                "display_name": .string(u.displayName),
                "verified": .bool(u.isVerified),
                "private": .bool(u.isPrivate),
            ]
            if !u.id.hasPrefix("u:") { o["user_id"] = .string(u.id) }
            if let url = platform.profileURL(for: u) { o["profile_url"] = .string(url.absoluteString) }
            return .object(o)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(JSON.array(rows))) ?? Data("[]".utf8)
    }

    /** One per line, as "@name"; someone known only by id (from an X archive) as the bare id. */
    static func text(_ users: [SocialUser]) -> String {
        guard !users.isEmpty else { return "" }
        return users.map { $0.username.isEmpty ? $0.id : "@" + $0.username }.joined(separator: "\n") + "\n"
    }

    /** "ksocial-instagram-jane-not-following-back-2026-11-25.csv" */
    static func fileName(platform: Platform, username: String, kind: ListKind, format: ExportFormat, date: Date = Date()) -> String {
        fileName(platform: platform, username: username, list: kind.slug, format: format, date: date)
    }

    /** "ksocial-instagram-bob-followers-2026-11-27.txt", for someone else's list. */
    static func fileName(platform: Platform, username: String, side: ListSide, format: ExportFormat, date: Date = Date()) -> String {
        fileName(platform: platform, username: username, list: side.rawValue, format: format, date: date)
    }

    private static func fileName(platform: Platform, username: String, list: String, format: ExportFormat, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        let safe = username.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
        let name = ["ksocial", platform.rawValue, safe.isEmpty ? nil : safe, list, f.string(from: date)]
            .compactMap { $0 }
            .joined(separator: "-")
        return "\(name).\(format.fileExtension)"
    }
}
