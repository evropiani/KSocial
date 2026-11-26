import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import KSocialCore

/** A fake network: answers each request from a handler and remembers what was asked. */
final class MockTransport: HTTPTransport, @unchecked Sendable {
    struct Reply {
        var status: Int = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data

        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            var h = ["Content-Type": "application/json"]
            h.merge(headers) { _, new in new }
            return Reply(status: status, headers: h, body: Data(text.utf8))
        }

        static func text(_ text: String, status: Int = 200) -> Reply {
            Reply(status: status, headers: ["Content-Type": "text/html"], body: Data(text.utf8))
        }
    }

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private let handler: (URLRequest) -> Reply
    /** Cookies the transport keeps itself, like a web view; nil for a plain one. */
    var live: [String: String]?

    init(_ handler: @escaping (URLRequest) -> Reply) {
        self.handler = handler
    }

    func liveCookies() async -> [String: String]? { lock.sync { live } }

    var requests: [URLRequest] { lock.sync { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.sync { _requests.append(request) }
        let reply = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        return (reply.body, response)
    }
}

let noSleep: Sleeper = { _ in }

func user(_ id: String, _ name: String? = nil, verified: Bool = false) -> SocialUser {
    SocialUser(id: id, username: name ?? "user\(id)", displayName: "User \(id)", isVerified: verified)
}

func bodyString(_ r: URLRequest) -> String {
    r.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
}

/** A client that does what it's told, for batch and model tests. */
final class FakeClient: SocialClient, @unchecked Sendable {
    let platform: Platform
    var cookies: [String: String]
    var profileResult: Profile
    var profileError: SocialError?
    var followerList: [SocialUser] = []
    var followingList: [SocialUser] = []
    /** Errors to throw for particular user ids. */
    var failures: [String: SocialError] = [:]
    private let lock = NSLock()
    private var _acted: [(BatchAction, String)] = []

    init(platform: Platform = .instagram, profile: Profile, cookies: [String: String] = ["sessionid": "s", "ds_user_id": "1", "csrftoken": "c"]) {
        self.platform = platform
        self.profileResult = profile
        self.cookies = cookies
    }

    var acted: [(BatchAction, String)] { lock.sync { _acted } }

    func profile() async throws -> Profile {
        if let profileError { throw profileError }
        return profileResult
    }

    func followers(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        progress(SyncProgress(phase: .followers, loaded: followerList.count, expected: expected))
        return followerList
    }

    func following(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        followingList
    }

    func unfollow(_ user: SocialUser) async throws {
        if let e = failures[user.id] { throw e }
        lock.sync { _acted.append((.unfollow, user.id)) }
    }

    func removeFollower(_ user: SocialUser) async throws {
        if let e = failures[user.id] { throw e }
        lock.sync { _acted.append((.removeFollower, user.id)) }
    }
}

func tempDir() -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ksocial-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func freshDefaults() -> UserDefaults {
    let name = "ksocial-tests-\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

/** Pretends to be the hidden web view: answers each page with a canned result. */
final class FakePages: PageDriver, @unchecked Sendable {
    struct Run { let script: String; let url: URL; let arguments: [String: String] }
    private let lock = NSLock()
    private var _runs: [Run] = []
    private let answer: (URL) -> String

    init(_ answer: @escaping (URL) -> String) {
        self.answer = answer
    }

    var runs: [Run] { lock.sync { _runs } }

    func run(_ script: String, at url: URL, arguments: [String: String]) async throws -> JSON {
        lock.sync { _runs.append(Run(script: script, url: url, arguments: arguments)) }
        return try JSON(data: Data(answer(url).utf8))
    }
}
