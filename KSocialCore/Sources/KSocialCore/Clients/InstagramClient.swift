import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Instagram through the same endpoints instagram.com uses in Safari, with
 * the cookies of a session signed in inside KSocial. There's no official API
 * for follower lists of personal accounts, so this is the only way to read
 * them and to unfollow or remove people from an app.
 *
 * Instagram turns away requests that don't come from a browser ("Please wait
 * a few minutes" on the very first one), so in the app the transport is a
 * hidden web view on instagram.com that sends them with fetch(): the
 * browser's own requests, with its cookies and headers. Only endpoints the
 * website itself calls are used.
 */
final class InstagramClient: SocialClient, @unchecked Sendable {
    let platform = Platform.instagram
    let userID: String
    private let jar: CookieJar
    private let transport: HTTPTransport
    /** Opens instagram.com's pages to act the way a person does; nil where there's no browser. */
    private let pages: PageDriver?
    private var ownUsername: String?
    private let sleep: Sleeper
    private let pageDelay: ClosedRange<Double>
    private let lock = NSLock()
    private var wwwClaim = "0"
    /** The site's build number, sent as X-Instagram-AJAX like the website does; read once per client. */
    private var ajax: String?
    private var warmedUp = false

    /** The web app's id, sent by instagram.com with every API call. */
    static let appID = "936619743392459"
    static let site = "https://www.instagram.com/"
    static let apiBase = "https://www.instagram.com/api/v1/"
    /** People per page of a list; the website asks for 12, more means fewer requests. */
    static let pageSize = 25
    /** Followers and following come in pages; past this many pages something is wrong. */
    static let maxPages = 4000
    /** Pages without anyone new, but with a way to the next one, before a list counts as over. */
    static let emptyPagesAllowed = 3
    /** A break longer than this isn't sat out in the middle of a list; the sync says so and stops. */
    static let longestBreak: TimeInterval = 1800

    init(
        cookies: [String: String],
        transport: HTTPTransport = URLSessionTransport(),
        pages: PageDriver? = nil,
        sleep: @escaping Sleeper = realSleeper,
        pageDelay: ClosedRange<Double> = 1.5...3.5
    ) throws {
        guard let id = Platform.instagram.userID(fromCookies: cookies), cookies["sessionid"] != nil else {
            throw SocialError.sessionExpired
        }
        self.userID = id
        self.jar = CookieJar(cookies)
        self.transport = transport
        self.pages = pages
        self.sleep = sleep
        self.pageDelay = pageDelay
    }

    var cookies: [String: String] { jar.all }

    // MARK: - Requests

    private func request(_ url: String, form: [(String, String)]? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = form == nil ? "GET" : "POST"
        r.setValue(KSocialHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        r.setValue(Self.appID, forHTTPHeaderField: "X-IG-App-ID")
        r.setValue("129477", forHTTPHeaderField: "X-ASBD-ID")
        r.setValue(lock.sync { wwwClaim }, forHTTPHeaderField: "X-IG-WWW-Claim")
        if let ajax = lock.sync({ ajax }) { r.setValue(ajax, forHTTPHeaderField: "X-Instagram-AJAX") }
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

    /** An API call, by its path under /api/v1/. */
    private func call(_ path: String, form: [(String, String)]? = nil) async throws -> JSON {
        try await call(url: Self.apiBase + path, form: form)
    }

    private func call(url: String, form: [(String, String)]? = nil) async throws -> JSON {
        let r = request(url, form: form)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(r)
        } catch {
            RequestLog.shared.add(platform: .instagram, request: r, error: error)
            throw error
        }
        RequestLog.shared.add(platform: .instagram, request: r, response: response, body: data)
        if let live = await transport.liveCookies() {
            jar.replace(with: live)
        } else {
            jar.update(from: response)
        }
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
            case 401: throw SocialError.sessionExpired
            case 403:
                // A web page saying no: often a rejected security token, not a signed-out session.
                let page = String(decoding: data.prefix(4000), as: UTF8.self)
                throw SocialError.http(403, page.contains("CSRF") ? "Instagram rejected the security token (CSRF)." : "Instagram refused the request.")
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
        KSocialHTTP.wait(response.value(forHTTPHeaderField: "Retry-After"))
    }

    // MARK: - Reading

    func profile() async throws -> Profile {
        var profile = Profile(userID: userID, username: "", displayName: "")
        // The Edit profile page's data: who is signed in.
        do {
            let form = try await call("accounts/edit/web_form_data/")["form_data"]
            profile.username = form["username"].text ?? ""
            profile.displayName = form["first_name"].string ?? ""
        } catch let error as SocialError where error != .sessionExpired && error != .challengeRequired {
            // Try the next way.
        }
        // The profile page's data: the counts and the picture.
        if !profile.username.isEmpty,
           let user = try? await call("users/web_profile_info/?username=\(KSocialHTTP.encode(profile.username))")["data"]["user"],
           !user.isNull {
            profile.followerCount = user["edge_followed_by"]["count"].int
            profile.followingCount = user["edge_follow"]["count"].int
            profile.avatarURL = (user["profile_pic_url_hd"].text ?? user["profile_pic_url"].text).flatMap(URL.init(string:))
            if profile.displayName.isEmpty { profile.displayName = user["full_name"].string ?? "" }
        }
        // The app API's user info, as a last resort.
        if profile.username.isEmpty || profile.followerCount == nil {
            if let user = try? await call("users/\(userID)/info/")["user"], !user.isNull {
                if profile.username.isEmpty { profile.username = user["username"].text ?? "" }
                if profile.displayName.isEmpty { profile.displayName = user["full_name"].string ?? "" }
                profile.avatarURL = profile.avatarURL ?? (user["hd_profile_pic_url_info"]["url"].text ?? user["profile_pic_url"].text).flatMap(URL.init(string:))
                profile.followerCount = profile.followerCount ?? user["follower_count"].int
                profile.followingCount = profile.followingCount ?? user["following_count"].int
            }
        }
        guard !profile.username.isEmpty else { throw SocialError.decoding("Instagram didn't say who is signed in.") }
        lock.sync { ownUsername = profile.username }
        return profile
    }

    func followers(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        try await list(.followers, of: userID, after: nil, upTo: .max) {
            progress(SyncProgress(phase: .followers, loaded: $0, expected: expected))
        }.users
    }

    func following(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        try await list(.following, of: userID, after: nil, upTo: .max) {
            progress(SyncProgress(phase: .following, loaded: $0, expected: expected))
        }.users
    }

    func list(_ side: ListSide, of id: String, after cursor: String?, upTo limit: Int,
              progress: @escaping @Sendable (Int) -> Void) async throws -> ListChunk {
        var users: [SocialUser] = []
        var seen = Set<String>()
        var maxID = cursor
        var waits = 0
        var emptyPages = 0
        progress(0)
        for _ in 0..<Self.maxPages {
            try Task.checkCancellation()
            var items: [(String, String)] = [("count", String(Self.pageSize))]
            if side == .followers { items.append(("search_surface", "follow_list_page")) }
            if let maxID { items.append(("max_id", maxID)) }
            let json: JSON
            do {
                json = try await call("friendships/\(id)/\(side.rawValue)/?" + KSocialHTTP.query(items))
            } catch SocialError.rateLimited(let after) where waits < 3 && (after ?? 0) <= Self.longestBreak {
                // Big accounts take many pages; when Instagram asks for a break, take one and carry on.
                waits += 1
                try await sleep(max(after ?? 0, Double(90 * waits)))
                continue
            }
            // An answer without a list isn't the end of the list: it's no answer.
            guard case .array = json["users"] else {
                throw SocialError.decoding("Instagram sent no list of people.")
            }
            let before = users.count
            for u in Self.parseUsers(json) where seen.insert(u.id).inserted { users.append(u) }
            progress(users.count)
            // Only a page that names no next one ends the list. Now and then one
            // in the middle comes back empty, and the next goes on from there.
            guard let next = json["next_max_id"].text, next != maxID else {
                return ListChunk(users: users, next: nil)
            }
            emptyPages = users.count > before ? 0 : emptyPages + 1
            if emptyPages > Self.emptyPagesAllowed { return ListChunk(users: users, next: nil) }
            maxID = next
            if users.count >= limit { return ListChunk(users: users, next: next) }
            try await sleep(randomDelay(pageDelay))
        }
        return ListChunk(users: users, next: maxID)
    }

    func lookup(_ user: SocialUser) async throws -> Profile {
        if !user.username.isEmpty {
            let found = try await call("users/web_profile_info/?username=\(KSocialHTTP.encode(user.username))")["data"]["user"]
            guard let id = found["id"].text else { throw SocialError.notFound }
            return Profile(
                userID: id,
                username: found["username"].text ?? user.username,
                displayName: found["full_name"].string ?? "",
                avatarURL: (found["profile_pic_url_hd"].text ?? found["profile_pic_url"].text).flatMap(URL.init(string:)),
                followerCount: found["edge_followed_by"]["count"].int,
                followingCount: found["edge_follow"]["count"].int
            )
        }
        let found = try await call("users/\(user.id)/info/")["user"]
        guard !found.isNull else { throw SocialError.notFound }
        return Profile(
            userID: user.id,
            username: found["username"].text ?? "",
            displayName: found["full_name"].string ?? "",
            avatarURL: found["profile_pic_url"].text.flatMap(URL.init(string:)),
            followerCount: found["follower_count"].int,
            followingCount: found["following_count"].int
        )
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

    /**
     * Loads the site's main page once before acting, like opening
     * instagram.com does: it refreshes the session's cookies and gives the
     * build number the website sends with its requests.
     */
    private func warmUp() async {
        guard !lock.sync({ let was = warmedUp; warmedUp = true; return was }) else { return }
        var r = URLRequest(url: URL(string: Self.site)!)
        r.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await transport.send(r) else { return }
        RequestLog.shared.add(platform: .instagram, method: "GET", url: r.url, status: response.statusCode, note: "main page, \(data.count) bytes")
        if let live = await transport.liveCookies() { jar.replace(with: live) }
        if let revision = Self.serverRevision(in: String(decoding: data, as: UTF8.self)) {
            lock.sync { ajax = revision }
        }
    }

    static func serverRevision(in html: String) -> String? {
        for pattern in [#""server_revision":(\d+)"#, #""__spin_r":(\d+)"#, #""client_revision":(\d+)"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = html as NSString
            if let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 {
                return ns.substring(with: m.range(at: 1))
            }
        }
        return nil
    }

    private struct Attempt {
        let url: String
        let form: [(String, String)]
        /** Whether the answer shows the change was made. */
        let took: (JSON) -> Bool
    }

    /**
     * Tries each way of doing an action, the website's current one first.
     * Instagram moves these, and answers a retired one with 404 or 400; a
     * refusal (a block, a rate limit, a signed-out session) stops at once.
     */
    private func act(_ what: String, earlier: [String] = [], _ attempts: [Attempt]) async throws {
        await warmUp()
        var answers = earlier
        for attempt in attempts {
            do {
                let json = try await call(url: attempt.url, form: attempt.form)
                if attempt.took(json) { return }
                answers.append("OK, but no change")
            } catch let error as SocialError where Self.worthAnotherWay(error) {
                answers.append(Self.shortly(error))
            }
        }
        throw SocialError.actionFailed("Instagram didn't \(what). Its answers: \(answers.joined(separator: "; ")).")
    }

    /** An endpoint Instagram has moved or retired, or a request it didn't understand: as opposed to a refusal. */
    static func worthAnotherWay(_ error: SocialError) -> Bool {
        switch error {
        case .notFound, .http, .decoding: return true
        default: return false
        }
    }

    private static func shortly(_ error: SocialError) -> String {
        switch error {
        case .notFound: return "404"
        case .http(let code, let message): return message.isEmpty ? "\(code)" : "\(code) \(message)"
        case .decoding(let message): return message.hasPrefix("Instagram sent a web page") ? "a web page instead of data" : message
        default: return error.localizedDescription
        }
    }

    /**
     * Unfollows on the person's profile page (Following, then Unfollow), the
     * way the website does it now; the API endpoints are tried after that,
     * in case the page couldn't be used.
     */
    func unfollow(_ user: SocialUser) async throws {
        var earlier: [String] = []
        if let pages, !user.username.isEmpty {
            do {
                try await onPage(pages, InstagramPageScripts.unfollow,
                                 url: Self.pageURL(user.username + "/"), user: user,
                                 done: ["unfollowed", "notFollowing"], requestHint: "unfollow", relation: "following")
                return
            } catch let error as SocialError where Self.worthAnotherWay(error) {
                earlier.append(Self.shortly(error))
            }
        }
        let id = try await resolveID(user)
        try await act("unfollow \(user.handle)", earlier: earlier, [
            Attempt(url: Self.apiBase + "friendships/destroy/\(id)/", form: [
                ("container_module", "profile"),
                ("nav_chain", "PolarisProfilePostsTabRoot:profilePage:1:via_cold_start"),
                ("user_id", id),
            ], took: { $0["friendship_status"]["following"].bool != true }),
            Attempt(url: Self.site + "web/friendships/\(id)/unfollow/", form: [], took: { _ in true }),
        ])
    }

    /** Removes in your followers list (search, Remove, Remove), then tries the API endpoints. */
    func removeFollower(_ user: SocialUser) async throws {
        var earlier: [String] = []
        if let pages, !user.username.isEmpty {
            do {
                let me = try await myUsername()
                try await onPage(pages, InstagramPageScripts.removeFollower,
                                 url: Self.pageURL(me + "/followers/"), user: user,
                                 done: ["removed"], requestHint: "remove", relation: "followed_by")
                return
            } catch let error as SocialError where Self.worthAnotherWay(error) {
                earlier.append(Self.shortly(error))
            }
        }
        let id = try await resolveID(user)
        let stillFollows: (JSON) -> Bool = { $0["friendship_status"]["followed_by"].bool != true }
        try await act("remove \(user.handle)", earlier: earlier, [
            Attempt(url: Self.apiBase + "web/friendships/\(id)/remove_follower/", form: [], took: stillFollows),
            Attempt(url: Self.apiBase + "friendships/remove_follower/\(id)/", form: [
                ("container_module", "profile"),
                ("user_id", id),
            ], took: stillFollows),
            Attempt(url: Self.site + "web/friendships/\(id)/remove_follower/", form: [], took: stillFollows),
        ])
    }

    /** A page of the site, in English so the scripts find the buttons. */
    static func pageURL(_ path: String) -> URL {
        URL(string: site + path + "?hl=en")!
    }

    private func myUsername() async throws -> String {
        if let known = lock.sync({ ownUsername }) { return known }
        return try await profile().username
    }

    /**
     * Opens a page and runs one of the scripts there. Instagram's own code
     * makes the request; the script reports what the page showed and which
     * requests went out, all of which goes in the request log.
     */
    private func onPage(_ pages: PageDriver, _ script: String, url: URL, user: SocialUser,
                        done: Set<String>, requestHint: String, relation: String) async throws {
        let result: JSON
        do {
            result = try await pages.run(script, at: url, arguments: ["username": user.username])
        } catch {
            let failure = (error as? SocialError) ?? .network(error.localizedDescription)
            RequestLog.shared.add(platform: .instagram, method: "PAGE", url: url, status: nil, note: failure.localizedDescription)
            throw failure
        }
        let state = result["state"].text ?? "no answer"
        let detail = result["detail"].string ?? ""
        let seen = result["requests"].array
        let madeIt = seen.contains { r in
            let what = ((r["p"].text ?? "") + " " + (r["n"].text ?? "")).lowercased()
            return r["m"].text == "POST" && (r["s"].int ?? 0) == 200 && (what.contains(requestHint) || what.contains("destroy"))
        }
        let requests = seen.map { r -> String in
            let name = r["n"].text.map { " \($0)" } ?? ""
            return "\(r["m"].text ?? "?") \(r["p"].text ?? "?")\(name) → \(r["s"].int ?? 0)"
        }
        var note = state + (detail.isEmpty ? "" : ": \(detail)")
        if !requests.isEmpty { note += " | Instagram sent: " + requests.joined(separator: "; ") }
        let ok = done.contains(state)
        RequestLog.shared.add(platform: .instagram, method: "PAGE", url: url, status: ok ? 200 : nil, note: note)
        if ok { return }
        switch state {
        case "blocked":
            throw SocialError.actionBlocked("Instagram: \(detail)")
        case "challenge":
            throw SocialError.challengeRequired
        case "unsure":
            // The page didn't visibly change; ask Instagram directly before calling it either way.
            if madeIt { return }
            if let changed = await relationChanged(user, relation), changed { return }
            throw SocialError.decoding("the page didn't change after the tap")
        default:
            throw SocialError.decoding("on the page: \(note)")
        }
    }

    /** Whether Instagram now shows the relation (following / followed_by) as gone; nil when it won't say. */
    private func relationChanged(_ user: SocialUser, _ relation: String) async -> Bool? {
        guard !user.id.hasPrefix("u:"),
              let json = try? await call("friendships/show/\(user.id)/"),
              let value = json[relation].bool
        else { return nil }
        return !value
    }
}
