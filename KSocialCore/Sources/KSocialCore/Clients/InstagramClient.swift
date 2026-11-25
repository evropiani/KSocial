import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Instagram through the same endpoints instagram.com uses in Safari, with
 * the cookies of a session signed in inside KSocial. There's no official API
 * for follower lists of personal accounts, so this is the only way to read
 * them and to unfollow or remove people from an app.
 */
final class InstagramClient: SocialClient, @unchecked Sendable {
    let platform = Platform.instagram
    let userID: String
    private let jar: CookieJar
    private let transport: HTTPTransport
    private let sleep: Sleeper
    private let pageDelay: ClosedRange<Double>
    private let lock = NSLock()
    private var wwwClaim = "0"

    /** The web app's id, sent by instagram.com with every API call. */
    static let appID = "936619743392459"
    static let apiBase = "https://www.instagram.com/api/v1/"
    /** Followers and following come in pages; past this many pages something is wrong. */
    static let maxPages = 4000

    init(
        cookies: [String: String],
        transport: HTTPTransport = URLSessionTransport(),
        sleep: @escaping Sleeper = realSleeper,
        pageDelay: ClosedRange<Double> = 1.2...2.8
    ) throws {
        guard let id = Platform.instagram.userID(fromCookies: cookies), cookies["sessionid"] != nil else {
            throw SocialError.sessionExpired
        }
        self.userID = id
        self.jar = CookieJar(cookies)
        self.transport = transport
        self.sleep = sleep
        self.pageDelay = pageDelay
    }

    var cookies: [String: String] { jar.all }

    // MARK: - Requests

    private func request(_ path: String, form: [(String, String)]? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: Self.apiBase + path)!)
        r.httpMethod = form == nil ? "GET" : "POST"
        r.setValue(KSocialHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        r.setValue(Self.appID, forHTTPHeaderField: "X-IG-App-ID")
        r.setValue("129477", forHTTPHeaderField: "X-ASBD-ID")
        r.setValue(lock.sync { wwwClaim }, forHTTPHeaderField: "X-IG-WWW-Claim")
        r.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        r.setValue("https://www.instagram.com/", forHTTPHeaderField: "Referer")
        r.setValue(jar["csrftoken"] ?? "", forHTTPHeaderField: "X-CSRFToken")
        r.setValue(jar.header, forHTTPHeaderField: "Cookie")
        if let form {
            r.setValue("https://www.instagram.com", forHTTPHeaderField: "Origin")
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(KSocialHTTP.query(form).utf8)
        }
        return r
    }

    private func call(_ path: String, form: [(String, String)]? = nil) async throws -> JSON {
        let (data, response) = try await transport.send(request(path, form: form))
        jar.update(from: response)
        if let claim = response.value(forHTTPHeaderField: "x-ig-set-www-claim"), !claim.isEmpty {
            lock.sync { wwwClaim = claim }
        }
        return try Self.check(data: data, response: response)
    }

    /** Turns Instagram's ways of saying no into errors. */
    static func check(data: Data, response: HTTPURLResponse) throws -> JSON {
        let status = response.statusCode
        if let url = response.url, url.path.hasPrefix("/accounts/login") || url.path.hasPrefix("/challenge") {
            throw url.path.hasPrefix("/challenge") ? SocialError.challengeRequired : SocialError.sessionExpired
        }
        guard let json = try? JSON(data: data), json.object != nil else {
            switch status {
            case 401, 403: throw SocialError.sessionExpired
            case 404: throw SocialError.notFound
            case 429: throw SocialError.rateLimited(retryAfter: retryAfter(response))
            case 200..<300: throw SocialError.decoding("Instagram sent a web page instead of data. Signing in again usually fixes this.")
            default: throw SocialError.http(status, "")
            }
        }
        let message = json["message"].text ?? ""
        let lower = message.lowercased()
        if message == "login_required" || json["require_login"].bool == true || status == 401 {
            throw SocialError.sessionExpired
        }
        if message == "checkpoint_required" || message == "challenge_required" || !json["checkpoint_url"].isNull || !json["challenge"].isNull {
            throw SocialError.challengeRequired
        }
        if message == "feedback_required" || json["spam"].bool == true {
            let text = json["feedback_message"].text ?? json["feedback_title"].text ?? ""
            throw SocialError.actionBlocked(
                text.isEmpty
                    ? "Instagram has paused this action on your account for now (\"Try again later\"). Wait at least a day before trying again."
                    : "Instagram: \(text)"
            )
        }
        if status == 429 || lower.contains("wait a few minutes") || lower.contains("rate limit") {
            throw SocialError.rateLimited(retryAfter: retryAfter(response))
        }
        if status == 403 {
            if message.isEmpty || lower.contains("login") { throw SocialError.sessionExpired }
            throw SocialError.http(status, message)
        }
        if status == 404 { throw SocialError.notFound }
        if !(200..<300).contains(status) || json["status"].text == "fail" {
            throw SocialError.http(status, message)
        }
        return json
    }

    private static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
    }

    // MARK: - Reading

    func profile() async throws -> Profile {
        var profile = Profile(userID: userID, username: "", displayName: "")
        do {
            let user = try await call("users/\(userID)/info/")["user"]
            profile.username = user["username"].text ?? ""
            profile.displayName = user["full_name"].string ?? ""
            profile.avatarURL = (user["hd_profile_pic_url_info"]["url"].text ?? user["profile_pic_url"].text).flatMap(URL.init(string:))
            profile.followerCount = user["follower_count"].int
            profile.followingCount = user["following_count"].int
        } catch let error as SocialError where !error.stopsBatch {
            // Fall through to the settings page's data, which every web session can read.
        }
        if profile.username.isEmpty {
            let form = try await call("accounts/edit/web_form_data/")["form_data"]
            profile.username = form["username"].text ?? ""
            if profile.displayName.isEmpty { profile.displayName = form["first_name"].string ?? "" }
        }
        if profile.followerCount == nil, !profile.username.isEmpty,
           let user = try? await call("users/web_profile_info/?username=\(KSocialHTTP.encode(profile.username))")["data"]["user"] {
            profile.followerCount = user["edge_followed_by"]["count"].int
            profile.followingCount = user["edge_follow"]["count"].int
            if profile.avatarURL == nil {
                profile.avatarURL = (user["profile_pic_url_hd"].text ?? user["profile_pic_url"].text).flatMap(URL.init(string:))
            }
            if profile.displayName.isEmpty { profile.displayName = user["full_name"].string ?? "" }
        }
        guard !profile.username.isEmpty else { throw SocialError.decoding("Instagram didn't say who is signed in.") }
        return profile
    }

    func followers(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        try await list("followers", phase: .followers, expected: expected, progress: progress)
    }

    func following(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        try await list("following", phase: .following, expected: expected, progress: progress)
    }

    private func list(_ kind: String, phase: SyncProgress.Phase, expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        var users: [SocialUser] = []
        var seen = Set<String>()
        var maxID: String?
        var waits = 0
        progress(SyncProgress(phase: phase, loaded: 0, expected: expected))
        for _ in 0..<Self.maxPages {
            try Task.checkCancellation()
            var items: [(String, String)] = [("count", "50")]
            if kind == "followers" { items.append(("search_surface", "follow_list_page")) }
            if let maxID { items.append(("max_id", maxID)) }
            let json: JSON
            do {
                json = try await call("friendships/\(userID)/\(kind)/?" + KSocialHTTP.query(items))
            } catch SocialError.rateLimited(let after) where waits < 3 {
                // Big accounts take many pages; when Instagram asks for a break, take one and carry on.
                waits += 1
                try await sleep(max(after ?? 0, Double(90 * waits)))
                continue
            }
            let page = Self.parseUsers(json)
            for u in page where seen.insert(u.id).inserted { users.append(u) }
            progress(SyncProgress(phase: phase, loaded: users.count, expected: expected))
            guard let next = json["next_max_id"].text, next != maxID, !page.isEmpty else { break }
            maxID = next
            try await sleep(randomDelay(pageDelay))
        }
        return users
    }

    static func parseUsers(_ json: JSON) -> [SocialUser] {
        json["users"].array.compactMap { u in
            guard let id = u["pk_id"].text ?? u["pk"].text ?? u["id"].text, let username = u["username"].text else { return nil }
            return SocialUser(
                id: id,
                username: username,
                displayName: u["full_name"].string ?? "",
                avatarURL: u["profile_pic_url"].text.flatMap(URL.init(string:)),
                isVerified: u["is_verified"].bool ?? false,
                isPrivate: u["is_private"].bool ?? false
            )
        }
    }

    // MARK: - Acting

    /** People from a data download are known by name only; actions need the id. */
    private func resolveID(_ user: SocialUser) async throws -> String {
        guard user.id.hasPrefix("u:") else { return user.id }
        let json = try await call("users/web_profile_info/?username=\(KSocialHTTP.encode(user.username))")
        guard let id = json["data"]["user"]["id"].text else { throw SocialError.notFound }
        return id
    }

    func unfollow(_ user: SocialUser) async throws {
        let id = try await resolveID(user)
        _ = try await call("friendships/destroy/\(id)/", form: [
            ("container_module", "profile"),
            ("nav_chain", "PolarisProfileRoot:profilePage:1:via_cold_start"),
            ("user_id", id),
        ])
    }

    func removeFollower(_ user: SocialUser) async throws {
        let id = try await resolveID(user)
        _ = try await call("friendships/remove_follower/\(id)/", form: [
            ("container_module", "profile"),
            ("user_id", id),
        ])
    }
}
