import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/** Sends a request; a seam for tests. */
protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /**
     * The session's cookies as they stand now, for a transport that keeps
     * them itself (a web view does: it applies Set-Cookie on its own and
     * doesn't show it). Nil for one that doesn't.
     */
    func liveCookies() async -> [String: String]?
}

extension HTTPTransport {
    func liveCookies() async -> [String: String]? { nil }
}

struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    init(session: URLSession = URLSessionTransport.makeSession()) {
        self.session = session
    }

    /** No shared cookie jar and no cache: each account's cookies travel in its own header. */
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: SocialError.network(error.localizedDescription))
                } else if let http = response as? HTTPURLResponse {
                    continuation.resume(returning: (data ?? Data(), http))
                } else {
                    continuation.resume(throwing: SocialError.network("No response"))
                }
            }
            task.resume()
        }
    }
}

extension NSLock {
    /** Runs `body` holding the lock; usable from async code, unlike lock()/unlock(). */
    func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

/** Shared HTTP settings. */
enum KSocialHTTP {
    /**
     * The browser the requests say they come from. The app sets this to
     * Safari on the iPhone's own iOS version at launch, and uses the same
     * string in the sign-in web view, so the session looks the same throughout.
     */
    nonisolated(unsafe) static var userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1"

    static func safariUserAgent(iOSVersion: String) -> String {
        let parts = iOSVersion.split(separator: ".").map(String.init)
        let major = parts.first ?? "18"
        let minor = parts.count > 1 ? parts[1] : "0"
        let underscored = parts.prefix(3).joined(separator: "_")
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(underscored) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(major).\(minor) Mobile/15E148 Safari/604.1"
    }

    /** No wait a server asks for is taken to be longer than a day. */
    static let longestWait: TimeInterval = 86_400

    /** A wait as a server wrote it (Retry-After), or nil for anything that isn't a sensible number of seconds. */
    static func wait(_ text: String?) -> TimeInterval? {
        guard let text, let seconds = TimeInterval(text.trimmingCharacters(in: .whitespaces)), seconds.isFinite, seconds >= 0 else { return nil }
        return min(seconds, longestWait)
    }

    /** Percent-encodes a query value or form field strictly (only unreserved characters stay). */
    static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func query(_ items: [(String, String)]) -> String {
        items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }
}

/**
 * One account's web cookies. Requests send them all; responses that set new
 * values (a rotated CSRF token, say) update them, and the app saves the jar
 * back to the keychain afterwards.
 */
final class CookieJar: @unchecked Sendable {
    private var values: [String: String]
    private let lock = NSLock()

    init(_ values: [String: String]) {
        self.values = values
    }

    var all: [String: String] {
        lock.sync { values }
    }

    subscript(name: String) -> String? {
        lock.sync { values[name] }
    }

    /** Takes over a transport's own cookies wholesale. */
    func replace(with cookies: [String: String]) {
        guard !cookies.isEmpty else { return }
        lock.sync { values = cookies }
    }

    var header: String {
        all.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    func update(from response: HTTPURLResponse) {
        guard let url = response.url else { return }
        var fields: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            if let key = k as? String, let value = v as? String { fields[key] = value }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        guard !cookies.isEmpty else { return }
        lock.sync {
            for c in cookies {
                let expired = c.expiresDate.map { $0 < Date() } ?? false
                if expired || c.value.isEmpty || c.value == "\"\"" {
                    // Never drop the session itself on a stray header; the next request will tell.
                    if c.name != "sessionid" && c.name != "auth_token" { values.removeValue(forKey: c.name) }
                } else {
                    values[c.name] = c.value
                }
            }
        }
    }
}

/** What can go wrong talking to a platform, in words for the user. */
enum SocialError: Error, LocalizedError, Equatable {
    case sessionExpired
    case rateLimited(retryAfter: TimeInterval?)
    case actionBlocked(String)
    case challengeRequired
    case notFound
    case http(Int, String)
    case decoding(String)
    case network(String)
    /** Every way of doing an action was tried and none took. */
    case actionFailed(String)

    var errorDescription: String? {
        switch self {
        case .sessionExpired:
            return "The sign-in has expired. Sign in again in Settings."
        case .rateLimited(let after):
            if let after, after > 0 {
                let minutes = Int((min(after, KSocialHTTP.longestWait) / 60).rounded(.up))
                return "Too many requests. The platform asks to wait about \(minutes) min."
            }
            return "Too many requests. Wait a while before trying again."
        case .actionBlocked(let message):
            return message.isEmpty ? "The platform has blocked this action for now. Try again later." : message
        case .challengeRequired:
            return "The platform wants you to confirm it's you. Open the app or website, complete the check, then sign in again."
        case .notFound:
            return "The account could not be found."
        case .http(let code, let message):
            return message.isEmpty ? "The request failed (HTTP \(code))." : "The request failed (HTTP \(code)): \(message)"
        case .decoding(let message):
            return "Unexpected reply from the platform. \(message)"
        case .actionFailed(let message):
            return message
        case .network(let message):
            return "No connection: \(message)"
        }
    }

    /** A batch stops on these: carrying on would only make things worse. */
    var stopsBatch: Bool {
        switch self {
        case .sessionExpired, .rateLimited, .actionBlocked, .challengeRequired, .network: return true
        case .notFound, .http, .decoding, .actionFailed: return false
        }
    }
}

/** Waits between requests; tests replace it with one that doesn't. */
typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

let realSleeper: Sleeper = { seconds in
    guard seconds > 0 else { return }
    // Capped, since a server's "wait this long" ends up here and an enormous number can't be converted.
    try await Task.sleep(nanoseconds: UInt64(min(seconds, KSocialHTTP.longestWait) * 1_000_000_000))
}
