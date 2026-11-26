import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import KSocialCore

/** Unfollowing and removing on instagram.com's own pages, with the API as the fallback. */
final class PageActionTests: XCTestCase {
    let cookies = ["sessionid": "sess", "ds_user_id": "100", "csrftoken": "tok"]

    func posts(_ t: MockTransport) -> [URLRequest] { t.requests.filter { $0.httpMethod == "POST" } }

    func testUnfollowsOnTheProfilePage() async throws {
        RequestLog.shared.clear()
        let transport = MockTransport { _ in .json(#"{"status":"ok"}"#) }
        let pages = FakePages { _ in #"{"state":"unfollowed","requests":[{"m":"POST","p":"/graphql/query","s":200,"n":"usePolarisUnfollowMutation"}]}"# }
        let client = try InstagramClient(cookies: cookies, transport: transport, pages: pages, sleep: noSleep)
        try await client.unfollow(user("5", "bob"))
        XCTAssertEqual(pages.runs.map(\.url.absoluteString), ["https://www.instagram.com/bob/?hl=en"])
        XCTAssertEqual(pages.runs.first?.arguments, ["username": "bob"])
        XCTAssertEqual(pages.runs.first?.script, InstagramPageScripts.unfollow)
        XCTAssertTrue(transport.requests.isEmpty, "the API isn't touched when the page worked")
        let entry = RequestLog.shared.all.last
        XCTAssertEqual(entry?.method, "PAGE")
        XCTAssertEqual(entry?.status, 200)
        XCTAssertTrue(entry?.note.contains("usePolarisUnfollowMutation") == true, entry?.note ?? "")
    }

    func testAlreadyNotFollowingCountsAsDone() async throws {
        let pages = FakePages { _ in #"{"state":"notFollowing"}"# }
        let client = try InstagramClient(cookies: cookies, transport: MockTransport { _ in .json("{}") }, pages: pages, sleep: noSleep)
        try await client.unfollow(user("5", "bob"))
    }

    func testABlockOnThePageStopsThere() async throws {
        let transport = MockTransport { _ in .json(#"{"status":"ok"}"#) }
        let pages = FakePages { _ in #"{"state":"blocked","detail":"Try Again Later"}"# }
        let client = try InstagramClient(cookies: cookies, transport: transport, pages: pages, sleep: noSleep)
        do {
            try await client.unfollow(user("5", "bob"))
            XCTFail("expected a block")
        } catch SocialError.actionBlocked(let message) {
            XCTAssertTrue(message.contains("Try Again Later"))
        }
        XCTAssertTrue(posts(transport).isEmpty)
    }

    func testFallsBackToTheAPIWhenThePageCantBeUsed() async throws {
        let transport = MockTransport { r in
            if r.httpMethod == "GET" { return .text("<html></html>") }
            if r.url!.path.hasPrefix("/web/") { return .text("<html><title>Page Not Found &bull; Instagram</title></html>", status: 404) }
            return .text("<!DOCTYPE html><html class=\"_9dls touch\"></html>")
        }
        let pages = FakePages { _ in #"{"state":"noButton","detail":"bob 12 posts"}"# }
        let client = try InstagramClient(cookies: cookies, transport: transport, pages: pages, sleep: noSleep)
        do {
            try await client.unfollow(user("5", "bob"))
            XCTFail("expected a failure")
        } catch SocialError.actionFailed(let message) {
            XCTAssertTrue(message.contains("on the page: noButton"), message)
            XCTAssertTrue(message.contains("a web page instead of data"), message)
            XCTAssertTrue(message.contains("404"), message)
        }
        XCTAssertEqual(posts(transport).count, 2)
    }

    func testAnUnclearPageIsCheckedWithInstagram() async throws {
        let transport = MockTransport { r in
            if r.url!.path.contains("friendships/show/5") { return .json(#"{"following":false,"followed_by":true,"status":"ok"}"#) }
            return .json(#"{"status":"ok"}"#)
        }
        let pages = FakePages { _ in #"{"state":"unsure"}"# }
        let client = try InstagramClient(cookies: cookies, transport: transport, pages: pages, sleep: noSleep)
        try await client.unfollow(user("5", "bob"))
        XCTAssertTrue(posts(transport).isEmpty)
    }

    func testAnUnclearPageWithInstagramsOwnRequestIsDone() async throws {
        let transport = MockTransport { _ in .text("<html></html>") }
        let pages = FakePages { _ in #"{"state":"unsure","requests":[{"m":"POST","p":"/api/graphql","s":200,"n":"PolarisUnfollowMutation"}]}"# }
        let client = try InstagramClient(cookies: cookies, transport: transport, pages: pages, sleep: noSleep)
        try await client.unfollow(user("5", "bob"))
        XCTAssertTrue(posts(transport).isEmpty)
    }

    func testRemovesInYourFollowersList() async throws {
        let transport = MockTransport { r in
            if r.url!.absoluteString.contains("web_form_data") { return .json(#"{"form_data":{"username":"me"},"status":"ok"}"#) }
            return .json(#"{"status":"ok"}"#)
        }
        let pages = FakePages { _ in #"{"state":"removed"}"# }
        let client = try InstagramClient(cookies: cookies, transport: transport, pages: pages, sleep: noSleep)
        try await client.removeFollower(user("6", "zed"))
        try await client.removeFollower(user("7", "amy"))
        XCTAssertEqual(pages.runs.map(\.url.absoluteString), [
            "https://www.instagram.com/me/followers/?hl=en",
            "https://www.instagram.com/me/followers/?hl=en",
        ])
        XCTAssertEqual(pages.runs.map { $0.arguments["username"] }, ["zed", "amy"])
        XCTAssertEqual(pages.runs.first?.script, InstagramPageScripts.removeFollower)
        // Your own name is asked for once.
        XCTAssertEqual(transport.requests.filter { $0.url!.absoluteString.contains("web_form_data") }.count, 1)
        XCTAssertTrue(posts(transport).isEmpty)
    }

    func testThePageScriptsShareTheirHelpers() {
        XCTAssertTrue(InstagramPageScripts.unfollow.hasPrefix(InstagramPageScripts.common))
        XCTAssertTrue(InstagramPageScripts.removeFollower.hasPrefix(InstagramPageScripts.common))
        XCTAssertTrue(InstagramPageScripts.unfollow.contains("return done('unfollowed')"))
        XCTAssertTrue(InstagramPageScripts.removeFollower.contains("return done('removed')"))
        XCTAssertEqual(InstagramClient.pageURL("bob/").absoluteString, "https://www.instagram.com/bob/?hl=en")
    }
}
