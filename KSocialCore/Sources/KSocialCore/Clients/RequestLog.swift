import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * The last requests made to Instagram and X and what came back, in memory
 * only. Settings shows them, so that when something doesn't work the user
 * can send the exact answers along. Nothing here leaves the phone unless
 * they share it.
 */
final class RequestLog: @unchecked Sendable {
    static let shared = RequestLog()
    static let kept = 200

    struct Entry: Identifiable, Equatable, Sendable {
        let id = UUID()
        let date: Date
        let platform: Platform
        let method: String
        /** The path, with the names of query parameters but not their values. */
        let path: String
        /** Nil when no answer came at all. */
        let status: Int?
        let note: String
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    var all: [Entry] { lock.sync { entries } }

    func clear() { lock.sync { entries = [] } }

    func add(platform: Platform, method: String, url: URL?, status: Int?, note: String) {
        let entry = Entry(date: Date(), platform: platform, method: method, path: Self.path(of: url), status: status, note: note)
        lock.sync {
            entries.append(entry)
            if entries.count > Self.kept { entries.removeFirst(entries.count - Self.kept) }
        }
    }

    func add(platform: Platform, request: URLRequest, response: HTTPURLResponse, body: Data) {
        add(platform: platform, method: request.httpMethod ?? "GET", url: request.url, status: response.statusCode, note: Self.summary(body))
    }

    func add(platform: Platform, request: URLRequest, error: Error) {
        add(platform: platform, method: request.httpMethod ?? "GET", url: request.url, status: nil, note: error.localizedDescription)
    }

    static func path(of url: URL?) -> String {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "?" }
        let names = (components.queryItems ?? []).map(\.name)
        components.query = nil
        let base = components.path
        return names.isEmpty ? base : base + "?" + names.joined(separator: "&")
    }

    /** A line about a reply: the platform's own message when it gave one. */
    static func summary(_ data: Data) -> String {
        if let json = try? JSON(data: data), json.object != nil {
            var parts: [String] = []
            if let status = json["status"].text { parts.append("status: \(status)") }
            if let message = json["message"].text { parts.append("message: \(message)") }
            if let error = json["errors"][0]["message"].text {
                let code = json["errors"][0]["code"].int.map { " (\($0))" } ?? ""
                parts.append("error: \(error)\(code)")
            }
            if json["spam"].bool == true { parts.append("spam: true") }
            if let feedback = json["feedback_message"].text { parts.append("feedback: \(feedback)") }
            if let following = json["friendship_status"]["following"].bool { parts.append("following: \(following)") }
            return parts.isEmpty ? "JSON, \(data.count) bytes" : parts.joined(separator: ", ")
        }
        let text = String(decoding: data.prefix(4000), as: UTF8.self)
        if let start = text.range(of: "<title>"), let end = text.range(of: "</title>", range: start.upperBound..<text.endIndex) {
            let title = text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return "page: \(title.replacingOccurrences(of: "&bull;", with: "•"))"
        }
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.isEmpty ? "empty" : String(flat.prefix(160))
    }

    /** Everything as text, for sharing. */
    func text(appVersion: String = "") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = ["KSocial request log\(appVersion.isEmpty ? "" : " (\(appVersion))")"]
        for e in all {
            let status = e.status.map(String.init) ?? "no answer"
            lines.append("\(f.string(from: e.date)) \(e.platform.name) \(e.method) \(e.path) → \(status) \(e.note)")
        }
        return lines.joined(separator: "\n")
    }
}
