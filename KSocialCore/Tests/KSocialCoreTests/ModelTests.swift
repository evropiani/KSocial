import XCTest
@testable import KSocialCore

final class JSONTests: XCTestCase {
    func testReadsPathsAndBigNumbers() throws {
        let json = try JSON(data: Data(#"{"a":{"b":[1,{"c":"x"}]},"pk":58312345678901,"f":1.5,"t":true,"n":null}"#.utf8))
        XCTAssertEqual(json["a"]["b"][0].int, 1)
        XCTAssertEqual(json["a"]["b"][1]["c"].string, "x")
        XCTAssertEqual(json["pk"].string, "58312345678901")
        XCTAssertEqual(json["t"].bool, true)
        XCTAssertTrue(json["n"].isNull)
        XCTAssertTrue(json["missing"]["deeper"].isNull)
        XCTAssertNil(json["a"]["b"][9]["c"].string)
    }

    func testRoundTrips() throws {
        let value: JSON = ["userId": "123", "count": 50, "flag": false]
        let back = try JSON(data: value.encoded())
        XCTAssertEqual(back, value)
    }
}

final class PlatformTests: XCTestCase {
    func testUserIDFromCookies() {
        XCTAssertEqual(Platform.instagram.userID(fromCookies: ["ds_user_id": "42"]), "42")
        XCTAssertEqual(Platform.x.userID(fromCookies: ["twid": "u%3D1234567"]), "1234567")
        XCTAssertEqual(Platform.x.userID(fromCookies: ["twid": "\"u=99\""]), "99")
        XCTAssertNil(Platform.x.userID(fromCookies: ["twid": "x"]))
        XCTAssertNil(Platform.instagram.userID(fromCookies: [:]))
    }

    func testCookieDomains() {
        XCTAssertTrue(Platform.instagram.ownsCookieDomain(".instagram.com"))
        XCTAssertTrue(Platform.instagram.ownsCookieDomain("www.instagram.com"))
        XCTAssertFalse(Platform.instagram.ownsCookieDomain("notinstagram.com"))
        XCTAssertTrue(Platform.x.ownsCookieDomain(".x.com"))
        XCTAssertFalse(Platform.x.ownsCookieDomain("box.com"))
    }

    func testProfileURLs() {
        XCTAssertEqual(Platform.instagram.profileURL(for: user("1", "jane"))?.absoluteString, "https://www.instagram.com/jane/")
        XCTAssertEqual(Platform.x.profileURL(for: SocialUser(id: "77", username: ""))?.absoluteString, "https://x.com/i/user/77")
    }
}

final class RelationshipTests: XCTestCase {
    let a = user("1", "anna"), b = user("2", "ben"), c = user("3", "cara"), d = user("4", "dan")

    func testLists() {
        let snap = Snapshot(takenAt: Date(), source: .live, followers: [a, b, c], following: [b, c, d])
        let r = Relationships(snapshot: snap, previous: nil)
        XCTAssertEqual(r.notFollowingBack, [d])
        XCTAssertEqual(r.fans, [a])
        XCTAssertEqual(r.mutuals, [b, c])
        XCTAssertTrue(r.newFollowers.isEmpty)
        XCTAssertTrue(r.followsYou(a))
        XCTAssertFalse(r.youFollow(a))
    }

    func testDiffByID() {
        let old = Snapshot(takenAt: Date(), source: .live, followers: [a, b], following: [])
        var renamed = b
        renamed.username = "benjamin"
        let new = Snapshot(takenAt: Date(), source: .live, followers: [renamed, c], following: [])
        let r = Relationships(snapshot: new, previous: old)
        XCTAssertEqual(r.newFollowers.map(\.id), ["3"])
        XCTAssertEqual(r.lostFollowers.map(\.id), ["1"])
    }

    func testDiffAgainstInstagramImportUsesNames() {
        let imported = Snapshot(takenAt: Date(), source: .imported,
                                followers: [SocialUser(id: "u:anna", username: "anna"), SocialUser(id: "u:ben", username: "Ben")],
                                following: [])
        let live = Snapshot(takenAt: Date(), source: .live, followers: [b, c], following: [])
        let diff = Relationships.diff(old: imported, new: live)
        XCTAssertEqual(diff.gained.map(\.username), ["cara"])
        XCTAssertEqual(diff.lost.map(\.username), ["anna"])
    }

    func testDiffAgainstXArchiveUsesIDs() {
        let archive = Snapshot(takenAt: Date(), source: .imported,
                               followers: [SocialUser(id: "1", username: ""), SocialUser(id: "2", username: "")], following: [])
        let live = Snapshot(takenAt: Date(), source: .live, followers: [b, c], following: [])
        let diff = Relationships.diff(old: archive, new: live)
        XCTAssertEqual(diff.gained.map(\.id), ["3"])
        XCTAssertEqual(diff.lost.map(\.id), ["1"])
    }

    func testMixedSnapshotMatchesByName() {
        // Following from an Instagram download, followers from a live sync.
        let snap = Snapshot(takenAt: Date(), source: .imported,
                            followers: [a, b],
                            following: [SocialUser(id: "u:ben", username: "ben"), SocialUser(id: "u:zed", username: "zed")])
        let r = Relationships(snapshot: snap, previous: nil)
        XCTAssertEqual(r.notFollowingBack.map(\.username), ["zed"])
        XCTAssertEqual(r.fans.map(\.username), ["anna"])
    }

    func testFilter() {
        let users = [user("1", "zoe"), user("2", "Adam", verified: true), user("3", "mia")]
        XCTAssertEqual(UserFilter.apply(users, search: "", sort: .nameAscending, hideVerified: false).map(\.username), ["Adam", "mia", "zoe"])
        XCTAssertEqual(UserFilter.apply(users, search: "", sort: .recent, hideVerified: true).map(\.username), ["zoe", "mia"])
        XCTAssertEqual(UserFilter.apply(users, search: "@mi", sort: .recent, hideVerified: false).map(\.username), ["mia"])
        XCTAssertEqual(UserFilter.apply(users, search: "user 1", sort: .recent, hideVerified: false).map(\.username), ["zoe"])
    }

    func testBatchActions() {
        XCTAssertEqual(ListKind.notFollowingBack.batchAction, .unfollow)
        XCTAssertEqual(ListKind.followers.batchAction, .removeFollower)
        XCTAssertEqual(ListKind.fans.batchAction, .removeFollower)
    }
}

final class ExportTests: XCTestCase {
    func testCSVEscaping() {
        let users = [
            SocialUser(id: "1", username: "jane", displayName: "Jane, \"JJ\" Doe", isVerified: true),
            SocialUser(id: "u:bob", username: "bob", displayName: "=HYPERLINK(1)"),
        ]
        let csv = Exporter.csv(users, platform: .instagram)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "username,display_name,user_id,profile_url,verified,private")
        XCTAssertEqual(lines[1], "jane,\"Jane, \"\"JJ\"\" Doe\",1,https://www.instagram.com/jane/,yes,no")
        XCTAssertEqual(lines[2], "bob,'=HYPERLINK(1),,https://www.instagram.com/bob/,no,no")
    }

    func testJSONAndText() throws {
        let users = [SocialUser(id: "9", username: "", displayName: "")]
        let json = try JSON(data: Exporter.data(users, platform: .x, format: .json))
        XCTAssertEqual(json[0]["user_id"].string, "9")
        XCTAssertEqual(json[0]["profile_url"].string, "https://x.com/i/user/9")
        XCTAssertEqual(Exporter.text([user("1", "a"), SocialUser(id: "2", username: "")]), "@a\n2\n")
        XCTAssertEqual(Exporter.text([]), "")
    }

    func testFileName() {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 25; c.hour = 12
        let date = Calendar.current.date(from: c)!
        XCTAssertEqual(Exporter.fileName(platform: .instagram, username: "jane.doe", kind: .notFollowingBack, format: .csv, date: date),
                       "ksocial-instagram-jane.doe-not-following-back-2026-11-25.csv")
        XCTAssertEqual(Exporter.fileName(platform: .x, username: "bob", side: .following, format: .txt, date: date),
                       "ksocial-x-bob-following-2026-11-25.txt")
    }
}

final class ImportTests: XCTestCase {
    func testInstagramFollowersOldFormat() throws {
        let file = #"[{"title":"","media_list_data":[],"string_list_data":[{"href":"https://www.instagram.com/anna","value":"anna","timestamp":1}]},{"title":"","string_list_data":[{"href":"https://www.instagram.com/ben","value":"ben","timestamp":2}]}]"#
        let part = try DataImport.parse(name: "followers_1.json", data: Data(file.utf8), platform: .instagram)
        XCTAssertEqual(part.type, .followers)
        XCTAssertEqual(part.users.map(\.username), ["anna", "ben"])
        XCTAssertEqual(part.users[0].id, "u:anna")
    }

    func testInstagramFollowingNewFormat() throws {
        let file = #"{"relationships_following":[{"title":"cara","string_list_data":[{"href":"https://www.instagram.com/_u/cara","timestamp":1}]},{"title":"","string_list_data":[{"href":"https://www.instagram.com/_u/dan","timestamp":1}]}]}"#
        let part = try DataImport.parse(name: "following.json", data: Data(file.utf8), platform: .instagram)
        XCTAssertEqual(part.type, .following)
        XCTAssertEqual(part.users.map(\.username), ["cara", "dan"])
    }

    func testXArchive() throws {
        let file = """
        window.YTD.follower.part0 = [
          { "follower" : { "accountId" : "111", "userLink" : "https://twitter.com/intent/user?user_id=111" } },
          { "follower" : { "accountId" : "222", "userLink" : "https://twitter.com/intent/user?user_id=222" } }
        ]
        """
        let part = try DataImport.parse(name: "follower.js", data: Data(file.utf8), platform: .x)
        XCTAssertEqual(part.type, .followers)
        XCTAssertEqual(part.users.map(\.id), ["111", "222"])
        let following = "window.YTD.following.part0 = [ { \"following\" : { \"accountId\" : \"333\" } } ]"
        XCTAssertEqual(try DataImport.parse(name: "following.js", data: Data(following.utf8), platform: .x).type, .following)
    }

    func testWrongPlatformAndUnknownFiles() {
        let x = "window.YTD.follower.part0 = []"
        XCTAssertThrowsError(try DataImport.parse(name: "follower.js", data: Data(x.utf8), platform: .instagram)) {
            XCTAssertEqual($0 as? DataImport.Failure, .wrongPlatform("follower.js"))
        }
        XCTAssertThrowsError(try DataImport.parse(name: "likes.json", data: Data(#"{"likes_media_likes":[]}"#.utf8), platform: .instagram))
        XCTAssertThrowsError(try DataImport.read(files: [], platform: .x))
    }

    func testMergesPartsAndDedupes() throws {
        let one = #"[{"string_list_data":[{"value":"anna"}]},{"string_list_data":[{"value":"ben"}]}]"#
        let two = #"[{"string_list_data":[{"value":"ben"}]},{"string_list_data":[{"value":"cara"}]}]"#
        let lists = try DataImport.read(files: [("followers_1.json", Data(one.utf8)), ("followers_2.json", Data(two.utf8))], platform: .instagram)
        XCTAssertEqual(lists.followers?.map(\.username), ["anna", "ben", "cara"])
        XCTAssertNil(lists.following)
    }
}

final class SafetyTests: XCTestCase {
    func testWaits() {
        let p = ThrottlePolicy(delay: 10...20, burstSize: 3, burstPause: 100...200, dailyLimit: 5)
        for n in [1, 2, 4, 5] {
            let w = p.wait(afterAction: n)
            XCTAssertTrue((10...20).contains(w), "\(n): \(w)")
        }
        XCTAssertTrue((100...200).contains(p.wait(afterAction: 3)))
        XCTAssertTrue((100...200).contains(p.wait(afterAction: 6)))
    }

    func testLedgerRollsOverAtMidnight() {
        var ledger = DailyLedger()
        let day1 = Date(timeIntervalSince1970: 1_800_000_000)
        let day2 = day1.addingTimeInterval(86_400 * 1.5)
        ledger.record("a", on: day1)
        ledger.record("a", on: day1)
        ledger.record("b", on: day1)
        XCTAssertEqual(ledger.count(for: "a", on: day1), 2)
        XCTAssertEqual(ledger.remaining(for: "a", limit: 5, on: day1), 3)
        XCTAssertEqual(ledger.count(for: "a", on: day2), 0)
        ledger.record("a", on: day2)
        XCTAssertEqual(ledger.count(for: "a", on: day2), 1)
        XCTAssertEqual(ledger.count(for: "b", on: day2), 0)
    }

    func testPresetsGetSlowerTowardsCareful() {
        XCTAssertGreaterThan(SafetyPreset.careful.policy.delay.lowerBound, SafetyPreset.balanced.policy.delay.lowerBound)
        XCTAssertLessThan(SafetyPreset.careful.policy.dailyLimit, SafetyPreset.fast.policy.dailyLimit)
        XCTAssertTrue(SafetyPreset.balanced.summary.contains("200 a day"))
    }
}

final class FileStoreTests: XCTestCase {
    func testKeepsTheNewestSnapshots() {
        let store = FileStore(root: tempDir())
        for i in 0..<6 {
            store.appendSnapshot(Snapshot(takenAt: Date(timeIntervalSince1970: 1_000_000 + Double(i)), source: .live, followers: [user("\(i)")], following: []), for: "instagram-1")
        }
        let all = store.loadSnapshots("instagram-1", last: 10)
        XCTAssertEqual(all.count, FileStore.snapshotsKept)
        XCTAssertEqual(all.last?.followers.first?.id, "5")
        var latest = all.last!
        latest.followers = []
        store.replaceLatestSnapshot(latest, for: "instagram-1")
        XCTAssertEqual(store.loadSnapshots("instagram-1", last: 1).first?.followers.count, 0)
    }

    func testAccountsAndLedgerPersist() {
        let root = tempDir()
        let store = FileStore(root: root)
        let account = Account(platform: .x, userID: "5", username: "me", displayName: "", avatarURL: nil, followerCount: 1, followingCount: 2, addedAt: Date(), lastSyncedAt: nil, session: .active)
        store.saveAccounts([account])
        var ledger = DailyLedger()
        ledger.record(account.id)
        store.saveLedger(ledger)
        let again = FileStore(root: root)
        XCTAssertEqual(again.loadAccounts().first?.id, "x-5")
        XCTAssertEqual(again.loadLedger().count(for: "x-5"), 1)
    }
}
