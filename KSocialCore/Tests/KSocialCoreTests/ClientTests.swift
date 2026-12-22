import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import KSocialCore

final class InstagramClientTests: XCTestCase {
    let cookies = ["sessionid": "sess", "ds_user_id": "100", "csrftoken": "tok", "mid": "m"]

    func testNeedsASession() {
        XCTAssertThrowsError(try InstagramClient(cookies: ["csrftoken": "x"]))
    }

    func testPagesThroughFollowers() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url.contains("max_id=50") {
                return .json(#"{"users":[{"pk":3,"username":"cara","full_name":"Cara","is_verified":true,"is_private":false,"profile_pic_url":"https://cdn/x.jpg"}],"status":"ok"}"#)
            }
            return .json(#"{"users":[{"pk":1,"pk_id":"1","username":"anna","full_name":"Anna"},{"pk":2,"username":"ben","full_name":"","is_private":true}],"next_max_id":"50","big_list":true,"status":"ok"}"#,
                         headers: ["x-ig-set-www-claim": "hmac.claim"])
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        let users = try await client.followers(expected: 3) { _ in }
        XCTAssertEqual(users.map(\.username), ["anna", "ben", "cara"])
        XCTAssertEqual(users[2].isVerified, true)
        XCTAssertEqual(users[1].isPrivate, true)
        let first = transport.requests[0]
        XCTAssertTrue(first.url!.absoluteString.hasPrefix("https://www.instagram.com/api/v1/friendships/100/followers/?count=\(InstagramClient.pageSize)"))
        XCTAssertEqual(first.value(forHTTPHeaderField: "X-IG-App-ID"), InstagramClient.appID)
        XCTAssertEqual(first.value(forHTTPHeaderField: "X-CSRFToken"), "tok")
        XCTAssertTrue(first.value(forHTTPHeaderField: "Cookie")!.contains("sessionid=sess"))
        // The claim from the first reply goes with the next request.
        XCTAssertEqual(transport.requests[1].value(forHTTPHeaderField: "X-IG-WWW-Claim"), "hmac.claim")
    }

    /** The site's main page, with a build number in it. */
    static let homePage = #"<html><script>{"server_revision":1029384756,"client_revision":1}</script></html>"#

    func posts(_ t: MockTransport) -> [URLRequest] { t.requests.filter { $0.httpMethod == "POST" } }

    func testUnfollowAndRemove() async throws {
        let transport = MockTransport { r in
            if r.url!.absoluteString == "https://www.instagram.com/" { return .text(Self.homePage) }
            return .json(#"{"friendship_status":{"following":false,"followed_by":false},"status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        try await client.unfollow(user("555"))
        try await client.removeFollower(user("666"))
        // The main page is read once, first, and its build number goes with the actions.
        XCTAssertEqual(transport.requests.filter { $0.url!.absoluteString == "https://www.instagram.com/" }.count, 1)
        XCTAssertEqual(transport.requests.first?.url?.absoluteString, "https://www.instagram.com/")
        let unfollow = posts(transport)[0]
        XCTAssertEqual(unfollow.url!.absoluteString, "https://www.instagram.com/api/v1/friendships/destroy/555/")
        XCTAssertTrue(bodyString(unfollow).contains("user_id=555"))
        XCTAssertEqual(unfollow.value(forHTTPHeaderField: "Origin"), "https://www.instagram.com")
        XCTAssertEqual(unfollow.value(forHTTPHeaderField: "X-Instagram-AJAX"), "1029384756")
        XCTAssertEqual(posts(transport)[1].url!.absoluteString, "https://www.instagram.com/api/v1/web/friendships/666/remove_follower/")
        XCTAssertEqual(posts(transport).count, 2)
    }

    func testTriesTheOtherWaysWhenOneIsGoneOrNotUnderstood() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url == "https://www.instagram.com/" { return .text("<html></html>") }
            if url.contains("friendships/destroy/") { return .json(#"{"message":"","status":"fail"}"#, status: 404) }
            if url.contains("/api/v1/web/friendships/") { return .json(#"{"message":"Invalid request","status":"fail"}"#, status: 400) }
            if url.contains("/api/v1/friendships/remove_follower/") { return .text("<html><title>Page Not Found</title></html>", status: 404) }
            return .json(#"{"status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        try await client.unfollow(user("5"))
        try await client.removeFollower(user("6"))
        XCTAssertEqual(posts(transport).map { $0.url!.absoluteString }, [
            "https://www.instagram.com/api/v1/friendships/destroy/5/",
            "https://www.instagram.com/web/friendships/5/unfollow/",
            "https://www.instagram.com/api/v1/web/friendships/6/remove_follower/",
            "https://www.instagram.com/api/v1/friendships/remove_follower/6/",
            "https://www.instagram.com/web/friendships/6/remove_follower/",
        ])
        // Without a build number on the page, the header isn't made up.
        XCTAssertNil(posts(transport)[0].value(forHTTPHeaderField: "X-Instagram-AJAX"))
    }

    func testAnOKThatChangedNothingIsNotASuccess() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url.contains("friendships/destroy/") { return .json(#"{"friendship_status":{"following":true},"status":"ok"}"#) }
            if url.contains("/web/friendships/") { return .json(#"{"message":"","status":"fail"}"#, status: 405) }
            return .text("<html></html>")
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        do {
            try await client.unfollow(user("5", "bob"))
            XCTFail("expected a failure")
        } catch SocialError.actionFailed(let message) {
            XCTAssertTrue(message.contains("didn't unfollow @bob"), message)
            XCTAssertTrue(message.contains("OK, but no change"), message)
            XCTAssertTrue(message.contains("405"), message)
        }
    }

    func testRefusalsAreNotRetriedElsewhere() async throws {
        let transport = MockTransport { r in
            if r.httpMethod == "GET" { return .text("<html></html>") }
            return .json(#"{"message":"feedback_required","spam":true,"status":"fail"}"#, status: 400)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        do {
            try await client.unfollow(user("5"))
            XCTFail("expected a block")
        } catch SocialError.actionBlocked {}
        XCTAssertEqual(posts(transport).count, 1)
    }

    func testAForbiddenPageIsNotASignedOutSession() async throws {
        let transport = MockTransport { r in
            if r.httpMethod == "GET" { return .text("<html></html>") }
            return .text("<html><h1>Forbidden (403)</h1><p>CSRF verification failed.</p></html>", status: 403)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        do {
            try await client.unfollow(user("5"))
            XCTFail("expected a failure")
        } catch SocialError.actionFailed(let message) {
            XCTAssertTrue(message.contains("CSRF"), message)
        }
    }

    func testLogsRequestsAndAnswers() async throws {
        RequestLog.shared.clear()
        let transport = MockTransport { r in
            if r.httpMethod == "GET" { return .text("<html><title>Instagram</title></html>") }
            return .json(#"{"message":"Please wait a few minutes before you try again.","status":"fail"}"#, status: 429)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        try? await client.unfollow(user("5"))
        let log = RequestLog.shared.all.filter { $0.platform == .instagram }
        XCTAssertEqual(log.last?.status, 429)
        XCTAssertEqual(log.last?.method, "POST")
        XCTAssertEqual(log.last?.path, "/api/v1/friendships/destroy/5/")
        XCTAssertTrue(log.last?.note.contains("Please wait a few minutes") == true)
        XCTAssertTrue(RequestLog.shared.text().contains("→ 429"))
        XCTAssertEqual(RequestLog.path(of: URL(string: "https://x.com/a/b?variables=%7B%7D&features=1")), "/a/b?variables&features")
        XCTAssertEqual(RequestLog.summary(Data("<html><title>Page Not Found &bull; Instagram</title>".utf8)), "page: Page Not Found • Instagram")
    }

    func testReadsTheBuildNumber() {
        XCTAssertEqual(InstagramClient.serverRevision(in: #"..."__spin_r":1012345678,..."#), "1012345678")
        XCTAssertNil(InstagramClient.serverRevision(in: "nothing"))
    }

    func testTakesCookiesFromATransportThatKeepsThem() async throws {
        let transport = MockTransport { _ in .json(#"{"status":"ok"}"#) }
        transport.live = ["sessionid": "sess", "ds_user_id": "100", "csrftoken": "rotated", "rur": "new"]
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        try await client.unfollow(user("1"))
        XCTAssertEqual(client.cookies["csrftoken"], "rotated")
        XCTAssertEqual(client.cookies["rur"], "new")
    }

    func testResolvesImportedNamesBeforeActing() async throws {
        let transport = MockTransport { r in
            if r.url!.absoluteString.contains("web_profile_info") {
                return .json(#"{"data":{"user":{"id":"777","username":"zed"}},"status":"ok"}"#)
            }
            return .json(#"{"status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        try await client.unfollow(SocialUser(id: "u:zed", username: "zed"))
        XCTAssertEqual(posts(transport).last!.url!.absoluteString, "https://www.instagram.com/api/v1/friendships/destroy/777/")
    }

    func testErrors() {
        func check(_ status: Int, _ body: String, url: String = "https://www.instagram.com/api/v1/x/") -> SocialError? {
            let response = HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: nil, headerFields: nil)!
            do {
                _ = try InstagramClient.check(data: Data(body.utf8), response: response)
                return nil
            } catch {
                return error as? SocialError
            }
        }
        XCTAssertEqual(check(401, #"{"message":"login_required","status":"fail"}"#), .sessionExpired)
        XCTAssertEqual(check(400, #"{"message":"challenge_required","challenge":{"url":"x"},"status":"fail"}"#), .challengeRequired)
        if case .actionBlocked(let m)? = check(400, #"{"message":"feedback_required","spam":true,"feedback_message":"We restrict certain activity.","status":"fail"}"#) {
            XCTAssertTrue(m.contains("We restrict certain activity."))
        } else {
            XCTFail("expected a block")
        }
        XCTAssertEqual(check(429, #"{"message":"Please wait a few minutes before you try again.","status":"fail"}"#), .rateLimited(retryAfter: nil))
        XCTAssertEqual(check(200, "<html>login</html>", url: "https://www.instagram.com/accounts/login/?next=x"), .sessionExpired)
        if case .decoding? = check(200, "<html></html>") {} else { XCTFail("expected decoding") }
        XCTAssertNil(check(200, #"{"status":"ok"}"#))
        XCTAssertTrue(SocialError.rateLimited(retryAfter: nil).stopsBatch)
        XCTAssertFalse(SocialError.notFound.stopsBatch)
    }

    func testProfileUsesTheWebsitesEndpoints() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url.contains("web_form_data") { return .json(#"{"form_data":{"username":"me","first_name":"Me Myself"},"status":"ok"}"#) }
            if url.contains("web_profile_info") {
                return .json(#"{"data":{"user":{"full_name":"Me","edge_followed_by":{"count":10},"edge_follow":{"count":20},"profile_pic_url":"https://cdn/p.jpg"}},"status":"ok"}"#)
            }
            return .json(#"{"message":"Please wait a few minutes before you try again.","status":"fail"}"#, status: 429)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        let p = try await client.profile()
        XCTAssertEqual(p.username, "me")
        XCTAssertEqual(p.displayName, "Me Myself")
        XCTAssertEqual(p.followerCount, 10)
        XCTAssertEqual(p.followingCount, 20)
        XCTAssertEqual(p.avatarURL?.absoluteString, "https://cdn/p.jpg")
        // The app API's /info/ isn't asked when the website's endpoints answer.
        XCTAssertFalse(transport.requests.contains { $0.url!.absoluteString.contains("/info/") })
    }

    func testProfileFallsBackToTheAppAPI() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url.contains("/info/") {
                return .json(#"{"user":{"username":"me","full_name":"Me","follower_count":3,"following_count":4},"status":"ok"}"#)
            }
            return .json(#"{"message":"","status":"fail"}"#, status: 500)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        let p = try await client.profile()
        XCTAssertEqual(p.username, "me")
        XCTAssertEqual(p.followerCount, 3)
    }

    func testProfileStopsOnADeadSession() async throws {
        let transport = MockTransport { _ in .json(#"{"message":"login_required","status":"fail"}"#, status: 401) }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        do {
            _ = try await client.profile()
            XCTFail("expected an expired session")
        } catch SocialError.sessionExpired {}
    }

    func testWaitsOutARateLimitWhileSyncing() async throws {
        let calls = Counter()
        let transport = MockTransport { _ in
            if calls.next() == 1 { return .json(#"{"message":"Please wait a few minutes before you try again.","status":"fail"}"#, status: 429) }
            return .json(#"{"users":[{"pk":1,"username":"anna"}],"status":"ok"}"#)
        }
        let slept = Counter()
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: { _ in _ = slept.next() })
        let users = try await client.following(expected: nil) { _ in }
        XCTAssertEqual(users.count, 1)
        XCTAssertEqual(slept.value, 1)
    }

    func testAVeryLongBreakIsNotSatOut() async throws {
        let transport = MockTransport { _ in
            .json(#"{"message":"Please wait a few minutes before you try again.","status":"fail"}"#, status: 429, headers: ["Retry-After": "7200"])
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        do {
            _ = try await client.following(expected: nil) { _ in }
            XCTFail("expected a rate limit")
        } catch SocialError.rateLimited(let after) {
            XCTAssertEqual(after, 7200)
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testAnAnswerWithoutAListIsNotTheEndOfTheList() async throws {
        let transport = MockTransport { r in
            if r.url!.absoluteString.contains("max_id") { return .json(#"{"status":"ok"}"#) }
            return .json(#"{"users":[{"pk":1,"username":"anna"}],"next_max_id":"25","status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        do {
            _ = try await client.followers(expected: 50) { _ in }
            XCTFail("expected a failure")
        } catch SocialError.decoding {}
    }

    func testAnEmptyPageInTheMiddleDoesNotEndTheList() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url.contains("max_id=50") { return .json(#"{"users":[{"pk":2,"username":"ben"}],"status":"ok"}"#) }
            if url.contains("max_id=25") { return .json(#"{"users":[],"next_max_id":"50","status":"ok"}"#) }
            return .json(#"{"users":[{"pk":1,"username":"anna"}],"next_max_id":"25","status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        let users = try await client.followers(expected: 2) { _ in }
        XCTAssertEqual(users.map(\.username), ["anna", "ben"])
    }

    func testEmptyPagesDoNotGoOnForever() async throws {
        let calls = Counter()
        let transport = MockTransport { _ in .json(#"{"users":[],"next_max_id":"\#(calls.next())","status":"ok"}"#) }
        let client = try InstagramClient(cookies: cookies, transport: transport, sleep: noSleep)
        let users = try await client.followers(expected: 2) { _ in }
        XCTAssertTrue(users.isEmpty)
        XCTAssertEqual(calls.value, InstagramClient.emptyPagesAllowed + 1)
    }

    func testNonsensicalNumbersAreHarmless() throws {
        let json = try JSON(data: Data(#"{"big":1e300,"whole":12.0,"part":-3.7,"count":7}"#.utf8))
        XCTAssertNil(json["big"].int)
        XCTAssertEqual(json["whole"].int, 12)
        XCTAssertEqual(json["part"].int, -3)
        XCTAssertEqual(json["count"].int, 7)
        XCTAssertNil(JSON.double(.nan).int)
        XCTAssertEqual(KSocialHTTP.wait("120"), 120)
        XCTAssertEqual(KSocialHTTP.wait("1e300"), KSocialHTTP.longestWait)
        for text in ["inf", "nan", "-5", "soon", ""] { XCTAssertNil(KSocialHTTP.wait(text), text) }
        XCTAssertNil(KSocialHTTP.wait(nil))
        XCTAssertNotNil(SocialError.rateLimited(retryAfter: .infinity).errorDescription)
        XCTAssertNotNil(SocialError.rateLimited(retryAfter: 1e300).errorDescription)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.sync { n += 1; return n } }
    var value: Int { lock.sync { n } }
}

final class XClientTests: XCTestCase {
    let cookies = ["auth_token": "auth", "ct0": "csrf", "twid": "u%3D500"]

    static let html = """
    <html><head>
    <link rel="preload" href="https://abs.twimg.com/responsive-web/client-web/vendor.abc123.js" as="script">
    <script>window.__INITIAL_STATE__={"featureSwitch":{"defaultConfig":{"rweb_tipjar_consumption_enabled":{"value":true},"verified_phone_label_enabled":{"value":false}}}}</script>
    <script src="https://abs.twimg.com/responsive-web/client-web/main.f00d42a.js"></script>
    </head></html>
    """

    static let script = """
    e.exports={queryId:"FOLLOWERSID",operationName:"Followers",operationType:"query",metadata:{featureSwitches:["rweb_tipjar_consumption_enabled","verified_phone_label_enabled","brand_new_switch"],fieldToggles:[]}}},
    e.exports={queryId:"FOLLOWINGID",operationName:"Following",operationType:"query",metadata:{featureSwitches:["rweb_tipjar_consumption_enabled"],fieldToggles:[]}}},
    e.exports={queryId:"REMOVEID",operationName:"RemoveFollower",operationType:"mutation",metadata:{featureSwitches:[],fieldToggles:[]}}},
    e.exports={queryId:"USERID",operationName:"UserByRestId",operationType:"query",metadata:{featureSwitches:["verified_phone_label_enabled"],fieldToggles:[]}}}
    """

    func testReadsTheSitesScript() {
        let urls = XClient.scriptURLs(inHTML: Self.html)
        XCTAssertEqual(urls.first?.absoluteString, "https://abs.twimg.com/responsive-web/client-web/main.f00d42a.js")
        XCTAssertEqual(urls.count, 2)
        let defaults = XClient.featureDefaults(inHTML: Self.html)
        XCTAssertEqual(defaults["rweb_tipjar_consumption_enabled"], true)
        XCTAssertEqual(defaults["verified_phone_label_enabled"], false)
        let ops = XClient.operations(inScript: Self.script)
        XCTAssertEqual(ops["Followers"], XClient.Operation(queryID: "FOLLOWERSID", features: ["rweb_tipjar_consumption_enabled", "verified_phone_label_enabled", "brand_new_switch"]))
        XCTAssertEqual(ops["RemoveFollower"]?.queryID, "REMOVEID")
        XCTAssertEqual(XClient.missingFeatures(in: "The following features cannot be null: a_b, c_d"), ["a_b", "c_d"])
        XCTAssertEqual(XClient.missingFeatures(in: "Something else"), [])
    }

    static func page(users: [(String, String)], cursor: String, newShape: Bool) -> String {
        let entries = users.map { id, name -> String in
            let result = newShape
                ? #"{"__typename":"User","rest_id":"\#(id)","core":{"screen_name":"\#(name)","name":"\#(name.uppercased())"},"avatar":{"image_url":"https://pbs.twimg.com/p/\#(id)_normal.jpg"},"privacy":{"protected":true},"verification":{"verified":false},"is_blue_verified":true,"legacy":{}}"#
                : #"{"__typename":"User","rest_id":"\#(id)","legacy":{"screen_name":"\#(name)","name":"\#(name.uppercased())","profile_image_url_https":"https://pbs.twimg.com/p/\#(id)_normal.jpg","protected":false}}"#
            return #"{"entryId":"user-\#(id)","content":{"entryType":"TimelineTimelineItem","itemContent":{"itemType":"TimelineUser","user_results":{"result":\#(result)}}}}"#
        }
        let cursors = #"{"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","value":"\#(cursor)","cursorType":"Bottom"}},{"entryId":"cursor-top-1","content":{"entryType":"TimelineTimelineCursor","value":"-1|top","cursorType":"Top"}}"#
        return #"{"data":{"user":{"result":{"__typename":"User","timeline":{"timeline":{"instructions":[{"type":"TimelineClearCache"},{"type":"TimelineAddEntries","entries":[\#(entries.joined(separator: ",")),\#(cursors)]}]}}}}}}"#
    }

    func testParsesBothUserShapes() throws {
        let old = XClient.parseTimeline(try JSON(data: Data(Self.page(users: [("1", "anna")], cursor: "C1", newShape: false).utf8)))
        XCTAssertEqual(old.users.first?.username, "anna")
        XCTAssertEqual(old.users.first?.displayName, "ANNA")
        XCTAssertEqual(old.users.first?.avatarURL?.absoluteString, "https://pbs.twimg.com/p/1_bigger.jpg")
        XCTAssertEqual(old.cursor, "C1")
        let new = XClient.parseTimeline(try JSON(data: Data(Self.page(users: [("2", "ben")], cursor: "0|end", newShape: true).utf8)))
        XCTAssertEqual(new.users.first?.username, "ben")
        XCTAssertEqual(new.users.first?.isPrivate, true)
        XCTAssertEqual(new.users.first?.isVerified, true)
        XCTAssertNil(XClient.parseUser(try JSON(data: Data(#"{"__typename":"UserUnavailable","rest_id":"9"}"#.utf8))))
    }

    func testDiscoversRequestsRetriesFeaturesAndPages() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url == "https://x.com/home" { return .text(Self.html) }
            if url.hasSuffix("main.f00d42a.js") { return .text(Self.script) }
            if url.hasSuffix("vendor.abc123.js") { return .text("") }
            if url.contains("/FOLLOWERSID/Followers") {
                let query = r.url!.query ?? ""
                if !query.contains("surprise_switch") {
                    return .json(#"{"errors":[{"message":"The following features cannot be null: surprise_switch","code":336}]}"#, status: 400)
                }
                if query.contains("cursor") {
                    return .json(Self.page(users: [("3", "cara")], cursor: "0|done", newShape: true))
                }
                return .json(Self.page(users: [("1", "anna"), ("2", "ben")], cursor: "NEXT", newShape: false))
            }
            return .json(#"{"errors":[{"message":"unexpected","code":0}]}"#, status: 500)
        }
        let client = try XClient(cookies: cookies, transport: transport, sleep: noSleep)
        let users = try await client.followers(expected: nil) { _ in }
        XCTAssertEqual(users.map(\.username), ["anna", "ben", "cara"])
        let call = transport.requests.first { $0.url!.absoluteString.contains("Followers") }!
        XCTAssertEqual(call.value(forHTTPHeaderField: "Authorization"), "Bearer \(XClient.bearer)")
        XCTAssertEqual(call.value(forHTTPHeaderField: "X-Csrf-Token"), "csrf")
        let features = try JSON(data: Data(Self.queryValue("features", in: transport.requests.last!.url!).utf8))
        XCTAssertEqual(features["rweb_tipjar_consumption_enabled"].bool, true)
        XCTAssertEqual(features["verified_phone_label_enabled"].bool, false)
        XCTAssertEqual(features["brand_new_switch"].bool, false)
        XCTAssertEqual(features["surprise_switch"].bool, false)
        let variables = try JSON(data: Data(Self.queryValue("variables", in: transport.requests.last!.url!).utf8))
        XCTAssertEqual(variables["userId"].string, "500")
        XCTAssertEqual(variables["cursor"].string, "NEXT")
        // The site is read once per client.
        XCTAssertEqual(transport.requests.filter { $0.url!.absoluteString == "https://x.com/home" }.count, 1)
    }

    static func queryValue(_ name: String, in url: URL) -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name == name }?.value ?? ""
    }

    func testActions() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url == "https://x.com/home" { return .text(Self.html) }
            if url.hasSuffix("main.f00d42a.js") { return .text(Self.script) }
            if url.contains("friendships/destroy.json") { return .json(#"{"id_str":"42","screen_name":"bob"}"#) }
            if url.contains("REMOVEID/RemoveFollower") { return .json(#"{"data":{"remove_follower":{"unfollow_success_reason":"Unfollowed"}}}"#) }
            return .text("", status: 404)
        }
        let client = try XClient(cookies: cookies, transport: transport, sleep: noSleep)
        try await client.unfollow(SocialUser(id: "42", username: ""))
        try await client.removeFollower(user("43"))
        let unfollow = transport.requests.first { $0.url!.absoluteString.contains("destroy.json") }!
        XCTAssertEqual(unfollow.httpMethod, "POST")
        XCTAssertTrue(bodyString(unfollow).contains("user_id=42"))
        let remove = transport.requests.first { $0.url!.absoluteString.contains("RemoveFollower") }!
        let body = try JSON(data: remove.httpBody!)
        XCTAssertEqual(body["variables"]["target_user_id"].string, "43")
        XCTAssertEqual(body["queryId"].string, "REMOVEID")
    }

    /** A client whose every request but the site's own pages gets this answer. */
    private func answering(_ body: String) throws -> XClient {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url == "https://x.com/home" { return .text(Self.html) }
            if url.hasSuffix("main.f00d42a.js") { return .text(Self.script) }
            return .json(body)
        }
        return try XClient(cookies: cookies, transport: transport, sleep: noSleep)
    }

    func testAnActionXDidNotDoIsNotASuccess() async throws {
        let answers = [
            #"{"data":{},"errors":[{"message":"Something new went wrong","code":9999}]}"#,
            #"{"data":{"remove_follower":null},"errors":[{"message":"Something new went wrong"}]}"#,
            #"{"id_str":"42","data":{"remove_follower":{}},"errors":[{"message":"Something new went wrong"}]}"#,
            #"{"data":{}}"#,
            #"{"ok":true}"#,
        ]
        for answer in answers {
            let client = try answering(answer)
            for action in [BatchAction.unfollow, .removeFollower] {
                do {
                    try await client.perform(action, on: user("42"))
                    XCTFail("\(action) should fail on \(answer)")
                } catch SocialError.actionFailed(let message) {
                    XCTAssertEqual(message.contains("Something new went wrong"), answer.contains("errors"), message)
                }
            }
        }
    }

    func testAnAnswerWithoutAListIsNotAnEmptyList() async throws {
        for answer in [#"{"data":{"user":{}}}"#, #"{"data":{"user":{"result":{"__typename":"UserUnavailable"}}},"errors":[{"message":"Timeout"}]}"#] {
            let client = try answering(answer)
            do {
                _ = try await client.followers(expected: 10) { _ in }
                XCTFail("expected a failure on \(answer)")
            } catch SocialError.decoding(let message) {
                XCTAssertEqual(message.contains("Timeout"), answer.contains("Timeout"), message)
            }
        }
        // Nobody on the list, said properly, is an empty list.
        let nobody = #"{"data":{"user":{"result":{"timeline":{"timeline":{"instructions":[{"type":"TimelineAddEntries","entries":[{"content":{"entryType":"TimelineTimelineCursor","value":"0|end","cursorType":"Bottom"}}]}]}}}}}}"#
        let users = try await answering(nobody).followers(expected: 0) { _ in }
        XCTAssertTrue(users.isEmpty)
    }

    func testErrors() {
        func check(_ status: Int, _ body: String, headers: [String: String]? = nil) -> SocialError? {
            let response = HTTPURLResponse(url: URL(string: "https://x.com/i/api/x")!, statusCode: status, httpVersion: nil, headerFields: headers)!
            do {
                _ = try XClient.check(data: Data(body.utf8), response: response)
                return nil
            } catch {
                return error as? SocialError
            }
        }
        XCTAssertEqual(check(401, #"{"errors":[{"code":32,"message":"Could not authenticate you."}]}"#), .sessionExpired)
        XCTAssertEqual(check(403, #"{"errors":[{"code":353,"message":"This request requires a matching csrf cookie and header."}]}"#), .sessionExpired)
        XCTAssertEqual(check(403, #"{"errors":[{"code":326,"message":"locked"}]}"#), .challengeRequired)
        if case .actionBlocked? = check(403, #"{"errors":[{"code":226,"message":"This request looks like it might be automated."}]}"#) {} else { XCTFail() }
        let reset = String(Int(Date().timeIntervalSince1970) + 600)
        if case .rateLimited(let after)? = check(429, "Rate limit exceeded", headers: ["x-rate-limit-reset": reset]) {
            XCTAssertEqual(after ?? 0, 600, accuracy: 5)
        } else {
            XCTFail()
        }
        XCTAssertEqual(check(200, #"{"errors":[{"message":"Something","code":0}]}"#), .http(200, "Something"))
        XCTAssertNil(check(200, #"{"data":{"user":{}}}"#))
    }
}
