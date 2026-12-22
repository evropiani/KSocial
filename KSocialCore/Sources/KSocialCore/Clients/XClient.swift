import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * X through the endpoints x.com itself uses, with the cookies of a session
 * signed in inside KSocial. The official API charges for follower lists and
 * has no way to remove a follower, so this is how an app can do both.
 *
 * x.com's GraphQL requests are named (Followers, Following, RemoveFollower…)
 * but their ids change with every release of the site, so KSocial reads the
 * current ids, and the feature switches each one expects, from x.com's own
 * script, the way the site does.
 */
final class XClient: SocialClient, @unchecked Sendable {
    let platform = Platform.x
    let userID: String
    private let jar: CookieJar
    private let transport: HTTPTransport
    private let sleep: Sleeper
    private let pageDelay: ClosedRange<Double>
    private let lock = NSLock()
    private var catalog: Catalog?
    /** Switches x.com asked for that its script didn't list; remembered for the client's later requests. */
    private var learnedFeatures: [String: Bool] = [:]

    /** The public token of x.com's web app; it's in the site's script for every visitor. */
    static let bearer = "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA"
    static let maxPages = 4000
    /** Pages without anyone new, but with a way to the next one, before a list counts as over. */
    static let emptyPagesAllowed = 3

    struct Operation: Equatable, Sendable {
        var queryID: String
        var features: [String]
    }

    struct Catalog: Equatable, Sendable {
        var operations: [String: Operation]
        var featureDefaults: [String: Bool]
    }

    /** Used when x.com's script can't be read; x.com changes these, so they may be out of date. */
    static let fallbackOperations: [String: Operation] = [
        "Followers": Operation(queryID: "IOh4aS6UdGWGJUYTqliQ7Q", features: []),
        "Following": Operation(queryID: "zx6e-TLzRkeDO_a7p4b3JQ", features: []),
        "UserByRestId": Operation(queryID: "LWxkCeL8Hlx0-f24DmPAJw", features: []),
        "RemoveFollower": Operation(queryID: "QpNfg0kpPRfjROQ_9eOLXA", features: []),
    ]

    static let neededOperations: Set<String> = ["Followers", "Following", "UserByRestId", "RemoveFollower"]

    init(
        cookies: [String: String],
        transport: HTTPTransport = URLSessionTransport(),
        sleep: @escaping Sleeper = realSleeper,
        pageDelay: ClosedRange<Double> = 1.5...3.0
    ) throws {
        guard let id = Platform.x.userID(fromCookies: cookies), cookies["auth_token"] != nil, cookies["ct0"] != nil else {
            throw SocialError.sessionExpired
        }
        self.userID = id
        self.jar = CookieJar(cookies)
        self.transport = transport
        self.sleep = sleep
        self.pageDelay = pageDelay
    }

    var cookies: [String: String] { jar.all }

    // MARK: - Finding x.com's current requests

    private func loadCatalog() async throws -> Catalog {
        if let cached = lock.sync({ catalog }) { return cached }

        var page = URLRequest(url: URL(string: "https://x.com/home")!)
        page.setValue(KSocialHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        page.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        page.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        page.setValue(jar.header, forHTTPHeaderField: "Cookie")
        var found: [String: Operation] = [:]
        var defaults: [String: Bool] = [:]
        if let (data, response) = try? await transport.send(page) {
            jar.update(from: response)
            let html = String(decoding: data, as: UTF8.self)
            defaults = Self.featureDefaults(inHTML: html)
            for url in Self.scriptURLs(inHTML: html).prefix(16) {
                var script = URLRequest(url: url)
                script.setValue(KSocialHTTP.userAgent, forHTTPHeaderField: "User-Agent")
                guard let (js, _) = try? await transport.send(script) else { continue }
                found.merge(Self.operations(inScript: String(decoding: js, as: UTF8.self))) { current, _ in current }
                if Self.neededOperations.isSubset(of: Set(found.keys)) { break }
            }
        }
        let result = Catalog(
            operations: Self.fallbackOperations.merging(found) { _, live in live },
            featureDefaults: defaults
        )
        lock.sync { catalog = result }
        return result
    }

    /** x.com's scripts, main first: that's where the GraphQL requests are listed. */
    static func scriptURLs(inHTML html: String) -> [URL] {
        let pattern = #"https://abs\.twimg\.com/responsive-web/client-web[A-Za-z-]*/[A-Za-z0-9_.~-]+\.js"#
        var urls: [String] = []
        for match in matches(pattern, in: html) where !urls.contains(match[0]) {
            urls.append(match[0])
        }
        let sorted = urls.filter { $0.contains("/main.") } + urls.filter { !$0.contains("/main.") }
        return sorted.compactMap(URL.init(string:))
    }

    /** The site's feature switches and their values, from the page's initial state. */
    static func featureDefaults(inHTML html: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for m in matches(#""([a-z0-9_]+)":\{"value":(true|false)\}"#, in: html) where out[m[1]] == nil {
            out[m[1]] = m[2] == "true"
        }
        return out
    }

    /** {queryId:"…",operationName:"Followers",operationType:"query",metadata:{featureSwitches:[…],…}} */
    static func operations(inScript js: String) -> [String: Operation] {
        let pattern = #"queryId:"([^"]+)",operationName:"([^"]+)",operationType:"[^"]+",metadata:\{featureSwitches:\[([^\]]*)\]"#
        var out: [String: Operation] = [:]
        for m in matches(pattern, in: js) {
            let features = m[3].split(separator: ",").map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" \n"))
            }.filter { !$0.isEmpty }
            out[m[2]] = Operation(queryID: m[1], features: features)
        }
        return out
    }

    /** "The following features cannot be null: a, b" → [a, b] */
    static func missingFeatures(in message: String) -> [String] {
        guard let range = message.range(of: "cannot be null:") else { return [] }
        return message[range.upperBound...]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))) }
            .filter { !$0.isEmpty }
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { i in
                let r = match.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }

    // MARK: - Requests

    private func baseRequest(_ url: URL, method: String) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue(KSocialHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("*/*", forHTTPHeaderField: "Accept")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        r.setValue("Bearer \(Self.bearer)", forHTTPHeaderField: "Authorization")
        r.setValue(jar["ct0"] ?? "", forHTTPHeaderField: "X-Csrf-Token")
        r.setValue("OAuth2Session", forHTTPHeaderField: "X-Twitter-Auth-Type")
        r.setValue("yes", forHTTPHeaderField: "X-Twitter-Active-User")
        r.setValue("en", forHTTPHeaderField: "X-Twitter-Client-Language")
        r.setValue("https://x.com/", forHTTPHeaderField: "Referer")
        r.setValue(jar.header, forHTTPHeaderField: "Cookie")
        if method == "POST" { r.setValue("https://x.com", forHTTPHeaderField: "Origin") }
        return r
    }

    private enum Retry: Error {
        case missingFeatures([String])
    }

    private func send(_ request: URLRequest) async throws -> JSON {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            RequestLog.shared.add(platform: .x, request: request, error: error)
            throw error
        }
        RequestLog.shared.add(platform: .x, request: request, response: response, body: data)
        jar.update(from: response)
        return try Self.check(data: data, response: response)
    }

    func graphQL(_ name: String, variables: JSON, post: Bool = false) async throws -> JSON {
        let catalog = try await loadCatalog()
        guard let op = catalog.operations[name] else {
            throw SocialError.decoding("x.com's \(name) request could not be found.")
        }
        var attempt = 0
        while true {
            var features: [String: JSON] = [:]
            for f in op.features { features[f] = .bool(catalog.featureDefaults[f] ?? false) }
            for (k, v) in lock.sync({ learnedFeatures }) { features[k] = .bool(v) }
            let path = "https://x.com/i/api/graphql/\(op.queryID)/\(name)"
            var request: URLRequest
            if post {
                request = baseRequest(URL(string: path)!, method: "POST")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                var body: [String: JSON] = ["variables": variables, "queryId": .string(op.queryID)]
                if !features.isEmpty { body["features"] = .object(features) }
                request.httpBody = JSON.object(body).encoded()
            } else {
                var items = [("variables", variables.encodedString)]
                if !features.isEmpty { items.append(("features", JSON.object(features).encodedString)) }
                request = baseRequest(URL(string: path + "?" + KSocialHTTP.query(items))!, method: "GET")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            do {
                return try await send(request)
            } catch Retry.missingFeatures(let names) where attempt < 3 {
                attempt += 1
                lock.sync {
                    for n in names { learnedFeatures[n] = catalog.featureDefaults[n] ?? false }
                }
            } catch Retry.missingFeatures {
                throw SocialError.decoding("x.com changed how its \(name) request works.")
            }
        }
    }

    /** Turns X's ways of saying no into errors. */
    static func check(data: Data, response: HTTPURLResponse) throws -> JSON {
        let status = response.statusCode
        let json = try? JSON(data: data)
        let errors = json?["errors"].array ?? []
        let message = errors.first?["message"].text ?? ""
        let code = errors.first?["code"].int
        if status == 400 || status == 200 {
            let missing = missingFeatures(in: message)
            if !missing.isEmpty { throw Retry.missingFeatures(missing) }
        }
        if status == 429 || code == 88 {
            var after: TimeInterval?
            if let reset = response.value(forHTTPHeaderField: "x-rate-limit-reset").flatMap(TimeInterval.init), reset.isFinite {
                after = min(max(0, reset - Date().timeIntervalSince1970), KSocialHTTP.longestWait)
            }
            throw SocialError.rateLimited(retryAfter: after)
        }
        if status == 401 || code == 32 || code == 89 || code == 215 || code == 353 {
            throw SocialError.sessionExpired
        }
        if code == 326 || code == 64 {
            throw SocialError.challengeRequired
        }
        if code == 226 || code == 162 || code == 158 {
            throw SocialError.actionBlocked(message.isEmpty ? "X has blocked this action for now. Try again later." : "X: \(message)")
        }
        if status == 404 || code == 34 || code == 50 || code == 63 {
            throw SocialError.notFound
        }
        guard (200..<300).contains(status) else {
            if status == 403 && json == nil { throw SocialError.sessionExpired }
            throw SocialError.http(status, message)
        }
        guard let json, json.object != nil || !json.array.isEmpty else {
            throw SocialError.decoding("x.com sent something other than data.")
        }
        // GraphQL answers 200 with only "errors" when something is off.
        if json["data"].isNull && !errors.isEmpty && json["id_str"].isNull {
            throw SocialError.http(status, message)
        }
        return json
    }

    // MARK: - Reading

    /** A profile by id, with its counts. */
    private func userByRestID(_ id: String) async throws -> Profile? {
        let json = try await graphQL("UserByRestId", variables: ["userId": .string(id), "withSafetyModeUserFields": true])
        let result = json["data"]["user"]["result"]
        guard let user = Self.parseUser(result) else { return nil }
        let legacy = result["legacy"]
        return Profile(
            userID: id,
            username: user.username,
            displayName: user.displayName,
            avatarURL: user.avatarURL,
            followerCount: legacy["followers_count"].int ?? result["relationship_counts"]["followers"].int,
            followingCount: legacy["friends_count"].int ?? result["relationship_counts"]["following"].int
        )
    }

    func lookup(_ user: SocialUser) async throws -> Profile {
        guard let found = try await userByRestID(user.id) else { throw SocialError.notFound }
        return found
    }

    func profile() async throws -> Profile {
        do {
            if let mine = try await userByRestID(userID) { return mine }
        } catch let error as SocialError where !error.stopsBatch {
            // Fall back to the account settings, which have the handle at least.
        }
        let settings = try await send(baseRequest(URL(string: "https://x.com/i/api/1.1/account/settings.json")!, method: "GET"))
        guard let name = settings["screen_name"].text else { throw SocialError.decoding("x.com didn't say who is signed in.") }
        return Profile(userID: userID, username: name, displayName: "")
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

    func list(_ side: ListSide, of id: String, after start: String?, upTo limit: Int,
              progress: @escaping @Sendable (Int) -> Void) async throws -> ListChunk {
        let operation = side == .followers ? "Followers" : "Following"
        var users: [SocialUser] = []
        var seen = Set<String>()
        var cursor = start
        var waits = 0
        var emptyPages = 0
        progress(0)
        for _ in 0..<Self.maxPages {
            try Task.checkCancellation()
            var variables: [String: JSON] = [
                "userId": .string(id),
                "count": 50,
                "includePromotedContent": false,
            ]
            if let cursor { variables["cursor"] = .string(cursor) }
            let json: JSON
            do {
                json = try await graphQL(operation, variables: .object(variables))
            } catch SocialError.rateLimited(let after) where waits < 2 {
                // X's window is 15 minutes; wait it out once or twice rather than fail a long sync.
                waits += 1
                try await sleep(min(max(after ?? 0, 60), 16 * 60))
                continue
            }
            // An answer without a list isn't the end of the list: it's no answer.
            guard Self.hasTimeline(json) else {
                let said = json["errors"][0]["message"].text.map { " It said: \($0)" } ?? ""
                throw SocialError.decoding("X sent no list of people.\(said)")
            }
            let page = Self.parseTimeline(json)
            let before = users.count
            for u in page.users where seen.insert(u.id).inserted { users.append(u) }
            progress(users.count)
            // "0|…" is X's cursor at the end. A page in the middle can come back
            // empty, and the next goes on from there.
            guard let next = page.cursor, next != cursor, !next.hasPrefix("0|"), next != "-1", next != "0" else {
                return ListChunk(users: users, next: nil)
            }
            emptyPages = users.count > before ? 0 : emptyPages + 1
            if emptyPages > Self.emptyPagesAllowed { return ListChunk(users: users, next: nil) }
            cursor = next
            if users.count >= limit { return ListChunk(users: users, next: next) }
            try await sleep(randomDelay(pageDelay))
        }
        return ListChunk(users: users, next: cursor)
    }

    /** What a Followers/Following answer tells the site to put on the page. */
    private static func instructions(_ json: JSON) -> [JSON] {
        let result = json["data"]["user"]["result"]
        var instructions = result["timeline"]["timeline"]["instructions"].array
        if instructions.isEmpty { instructions = result["timeline_v2"]["timeline"]["instructions"].array }
        if instructions.isEmpty { instructions = result["timeline"]["instructions"].array }
        return instructions
    }

    /** Whether an answer holds a list at all; an empty one still says so, with its cursors. */
    static func hasTimeline(_ json: JSON) -> Bool { !instructions(json).isEmpty }

    /** The users on one page of a Followers/Following timeline, and the cursor to the next page. */
    static func parseTimeline(_ json: JSON) -> (users: [SocialUser], cursor: String?) {
        let instructions = Self.instructions(json)
        var users: [SocialUser] = []
        var cursor: String?
        for instruction in instructions {
            var entries = instruction["entries"].array
            if !instruction["entry"].isNull { entries.append(instruction["entry"]) }
            for entry in entries {
                let content = entry["content"]
                let type = content["entryType"].text ?? content["__typename"].text ?? ""
                if type == "TimelineTimelineCursor" {
                    if content["cursorType"].text == "Bottom" { cursor = content["value"].text }
                } else if let user = parseUser(content["itemContent"]["user_results"]["result"]) {
                    users.append(user)
                }
            }
        }
        return (users, cursor)
    }

    /** A user from X's GraphQL, in both the older shape (all in "legacy") and the 2025 one ("core", "avatar"…). */
    static func parseUser(_ json: JSON) -> SocialUser? {
        var r = json
        if r["__typename"].text == "UserWithVisibilityResults" { r = r["user"] }
        guard r["__typename"].text != "UserUnavailable", let id = r["rest_id"].text else { return nil }
        let legacy = r["legacy"]
        let core = r["core"]
        let avatar = (r["avatar"]["image_url"].text ?? legacy["profile_image_url_https"].text)?
            .replacingOccurrences(of: "_normal.", with: "_bigger.")
        let verified = r["is_blue_verified"].bool == true
            || r["verification"]["verified"].bool == true
            || legacy["verified"].bool == true
        return SocialUser(
            id: id,
            username: core["screen_name"].text ?? legacy["screen_name"].text ?? "",
            displayName: core["name"].string ?? legacy["name"].string ?? "",
            avatarURL: avatar.flatMap(URL.init(string:)),
            isVerified: verified,
            isPrivate: r["privacy"]["protected"].bool ?? legacy["protected"].bool ?? false
        )
    }

    // MARK: - Acting

    func unfollow(_ user: SocialUser) async throws {
        var request = baseRequest(URL(string: "https://x.com/i/api/1.1/friendships/destroy.json")!, method: "POST")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(KSocialHTTP.query([
            ("include_profile_interstitial_type", "1"),
            ("include_blocking", "1"),
            ("include_blocked_by", "1"),
            ("include_followed_by", "1"),
            ("include_want_retweets", "1"),
            ("include_mute_edge", "1"),
            ("include_can_dm", "1"),
            ("include_can_media_tag", "1"),
            ("skip_status", "1"),
            ("user_id", user.id),
        ]).utf8)
        let answer = try await send(request)
        try Self.confirm(answer, that: !answer["id_str"].isNull || !answer["id"].isNull, "unfollow \(user.handle)")
    }

    func removeFollower(_ user: SocialUser) async throws {
        let answer = try await graphQL("RemoveFollower", variables: ["target_user_id": .string(user.id)], post: true)
        // {"data":{"remove_follower":{…}}} when it's done.
        let done = (answer["data"].object ?? [:]).values.contains { !$0.isNull }
        try Self.confirm(answer, that: done, "remove \(user.handle)")
    }

    /** X can answer 200 and still not have done it: an error beside the data, or data with nothing in it. */
    static func confirm(_ answer: JSON, that done: Bool, _ what: String) throws {
        if let message = answer["errors"][0]["message"].text {
            throw SocialError.actionFailed("X didn't \(what). It said: \(message)")
        }
        guard answer["errors"].array.isEmpty, done else {
            throw SocialError.actionFailed("X didn't say whether it could \(what), so it counts as not done.")
        }
    }
}
