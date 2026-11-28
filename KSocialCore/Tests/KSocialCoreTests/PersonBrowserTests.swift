import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import KSocialCore

/** Looking through someone else's followers and following. */
@MainActor
final class PersonBrowserTests: XCTestCase {
    let bob = SocialUser(id: "77", username: "bob", displayName: "Bob")
    var client: FakeClient!

    override func setUp() async throws {
        client = FakeClient(profile: Profile(userID: "1", username: "me", displayName: ""))
        client.theirs["77"] = [
            .followers: (0..<450).map { user("f\($0)", "fan\($0)") },
            .following: (0..<30).map { user("g\($0)", "pal\($0)") },
        ]
        client.lookups["77"] = Profile(userID: "77", username: "bob", displayName: "Bob", followerCount: 450, followingCount: 30)
    }

    func settle(_ browser: PersonBrowser) async {
        for _ in 0..<500 where browser.isLoading {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func testLoadsAStretchThenMoreThenEverything() async {
        let browser = PersonBrowser(person: bob, platform: .instagram, client: client, sleep: noSleep)
        browser.start(.followers)
        await settle(browser)
        XCTAssertEqual(browser.listing(.followers).users.count, PersonBrowser.stretch)
        XCTAssertFalse(browser.listing(.followers).finished)
        XCTAssertEqual(browser.expected(.followers), 450)
        // Starting again doesn't reload.
        browser.start(.followers)
        await settle(browser)
        XCTAssertEqual(client.listCalls, 1)

        browser.load(.followers)
        await settle(browser)
        XCTAssertEqual(browser.listing(.followers).users.count, 400)

        browser.load(.followers, all: true)
        await settle(browser)
        let listing = browser.listing(.followers)
        XCTAssertEqual(listing.users.count, 450)
        XCTAssertTrue(listing.finished)
        XCTAssertEqual(Set(listing.users.map(\.id)).count, 450, "no one twice")
        XCTAssertEqual(listing.users.first?.username, "fan0")
        XCTAssertEqual(listing.users.last?.username, "fan449")
    }

    func testShortListsFinishAtOnce() async {
        let browser = PersonBrowser(person: bob, platform: .x, client: client, sleep: noSleep)
        browser.start(.following)
        await settle(browser)
        XCTAssertEqual(browser.listing(.following).users.count, 30)
        XCTAssertTrue(browser.listing(.following).finished)
        // A finished list doesn't load again.
        browser.load(.following)
        await settle(browser)
        XCTAssertEqual(client.listCalls, 1)
    }

    func testAPrivateAccountSaysSo() async {
        client.listError = .http(400, "Not authorized to view user")
        let browser = PersonBrowser(person: bob, platform: .instagram, client: client, sleep: noSleep)
        browser.start(.followers)
        await settle(browser)
        XCTAssertTrue(browser.listing(.followers).error?.contains("Not authorized") == true)
        XCTAssertFalse(browser.listing(.followers).loading)
    }

    func testSomeoneKnownOnlyByNameNeedsTheLookup() async {
        let browser = PersonBrowser(person: SocialUser(id: "u:ghost", username: "ghost"), platform: .instagram, client: client, sleep: noSleep)
        browser.start(.followers)
        await settle(browser)
        XCTAssertNotNil(browser.listing(.followers).error)
        XCTAssertEqual(client.listCalls, 0)
    }

    func testWithoutAProfileTheListsStillLoadByID() async {
        client.lookups = [:]
        let browser = PersonBrowser(person: bob, platform: .instagram, client: client, sleep: noSleep)
        browser.start(.following)
        await settle(browser)
        XCTAssertEqual(browser.listing(.following).users.count, 30)
        XCTAssertNil(browser.expected(.following))
    }

    func testTheModelOnlyBrowsesWithASignIn() async throws {
        let model = AppModel(store: FileStore(root: tempDir()), secrets: MemorySecretStore(), defaults: freshDefaults(),
                             batch: BatchRunner(sleep: noSleep), makeClient: { [unowned self] _, _ in self.client })
        let imported = try model.importData(platform: .instagram, username: "me",
                                            files: [("followers_1.json", Data(#"[{"string_list_data":[{"value":"bob"}]}]"#.utf8))])
        XCTAssertThrowsError(try model.browser(for: bob, accountID: imported.id)) {
            XCTAssertEqual($0 as? AppModel.BrowseRefusal, .notSignedIn(.instagram))
        }
        let account = try await model.signIn(platform: .instagram, cookies: client.cookies)
        let browser = try model.browser(for: bob, accountID: account.id, sleep: noSleep)
        browser.start(.following)
        await settle(browser)
        XCTAssertEqual(browser.listing(.following).users.count, 30)
    }
}

/** The clients reading anyone's lists in stretches. */
final class OtherListsTests: XCTestCase {
    func testInstagramReadsSomeoneElsesListInStretches() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            let page = url.contains("max_id=2") ? 2 : (url.contains("max_id=1") ? 1 : 0)
            let users = (0..<25).map { #"{"pk":"\#(page * 25 + $0)","username":"u\#(page * 25 + $0)"}"# }.joined(separator: ",")
            let next = page < 2 ? #","next_max_id":"\#(page + 1)""# : ""
            return .json(#"{"users":[\#(users)]\#(next),"status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: ["sessionid": "s", "ds_user_id": "100", "csrftoken": "c"], transport: transport, sleep: noSleep)
        let first = try await client.list(.following, of: "555", after: nil, upTo: 30) { _ in }
        XCTAssertEqual(first.users.count, 50)
        XCTAssertEqual(first.next, "2")
        XCTAssertTrue(transport.requests[0].url!.absoluteString.contains("/friendships/555/following/"))
        let rest = try await client.list(.following, of: "555", after: first.next, upTo: 30) { _ in }
        XCTAssertEqual(rest.users.map(\.username).first, "u50")
        XCTAssertNil(rest.next)
        XCTAssertTrue(transport.requests.last!.url!.absoluteString.contains("max_id=2"))
    }

    func testInstagramLooksSomeoneUpByName() async throws {
        let transport = MockTransport { _ in
            .json(#"{"data":{"user":{"id":"555","username":"bob","full_name":"Bob","edge_followed_by":{"count":1200},"edge_follow":{"count":80}}},"status":"ok"}"#)
        }
        let client = try InstagramClient(cookies: ["sessionid": "s", "ds_user_id": "100", "csrftoken": "c"], transport: transport, sleep: noSleep)
        let found = try await client.lookup(SocialUser(id: "u:bob", username: "bob"))
        XCTAssertEqual(found.userID, "555")
        XCTAssertEqual(found.followerCount, 1200)
        XCTAssertEqual(found.followingCount, 80)
    }

    func testXReadsSomeoneElsesListInStretches() async throws {
        let transport = MockTransport { r in
            let url = r.url!.absoluteString
            if url == "https://x.com/home" { return .text(XClientTests.html) }
            if url.hasSuffix("main.f00d42a.js") { return .text(XClientTests.script) }
            if url.contains("Following") {
                let variables = XClientTests.queryValue("variables", in: r.url!)
                if variables.contains("C2") { return .json(XClientTests.page(users: [("3", "cara")], cursor: "0|end", newShape: true)) }
                return .json(XClientTests.page(users: [("1", "anna"), ("2", "ben")], cursor: "C2", newShape: false))
            }
            return .text("", status: 404)
        }
        let client = try XClient(cookies: ["auth_token": "a", "ct0": "c", "twid": "u%3D500"], transport: transport, sleep: noSleep)
        let first = try await client.list(.following, of: "999", after: nil, upTo: 2) { _ in }
        XCTAssertEqual(first.users.map(\.username), ["anna", "ben"])
        XCTAssertEqual(first.next, "C2")
        let call = transport.requests.first { $0.url!.absoluteString.contains("Following") }!
        XCTAssertTrue(XClientTests.queryValue("variables", in: call.url!).contains("\"999\""))
        let rest = try await client.list(.following, of: "999", after: first.next, upTo: 2) { _ in }
        XCTAssertEqual(rest.users.map(\.username), ["cara"])
        XCTAssertNil(rest.next)
    }
}
