import XCTest
@testable import KSocialCore

@MainActor
final class BatchRunnerTests: XCTestCase {
    func job(_ users: [SocialUser], action: BatchAction = .unfollow) -> BatchRunner.Job {
        BatchRunner.Job(action: action, accountID: "instagram-1", platform: .instagram, users: users, leftForTomorrow: 0)
    }

    func waitUntilDone(_ runner: BatchRunner) async {
        for _ in 0..<500 where runner.isActive {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func testRunsEveryone() async {
        let runner = BatchRunner(sleep: noSleep)
        let client = FakeClient(profile: Profile(userID: "1", username: "me", displayName: ""))
        var done: [String] = []
        var finished = false
        runner.start(job([user("a"), user("b"), user("c")]), client: client, policy: SafetyPreset.fast.policy,
                     onDone: { done.append($0.id) }, onFinish: { _, error in finished = true; XCTAssertNil(error) })
        await waitUntilDone(runner)
        XCTAssertEqual(done, ["a", "b", "c"])
        XCTAssertEqual(client.acted.map(\.1), ["a", "b", "c"])
        XCTAssertEqual(runner.state, .finished)
        XCTAssertEqual(runner.fraction, 1)
        XCTAssertTrue(finished)
    }

    func testCarriesOnPastAMissingAccountButStopsOnABlock() async {
        let runner = BatchRunner(sleep: noSleep)
        let client = FakeClient(profile: Profile(userID: "1", username: "me", displayName: ""))
        client.failures = ["b": .notFound, "c": .actionBlocked("Try again later")]
        var finishError: SocialError?
        runner.start(job([user("a"), user("b"), user("c"), user("d")], action: .removeFollower), client: client, policy: SafetyPreset.fast.policy,
                     onDone: { _ in }, onFinish: { _, error in finishError = error })
        await waitUntilDone(runner)
        XCTAssertEqual(client.acted.map(\.1), ["a"])
        XCTAssertEqual(runner.failures.map(\.user.id), ["b", "c"])
        XCTAssertEqual(runner.state, .stopped("Try again later"))
        XCTAssertEqual(finishError, .actionBlocked("Try again later"))
    }

    func testStopsWhenTheSameThingKeepsFailing() async {
        let runner = BatchRunner(sleep: noSleep)
        let client = FakeClient(profile: Profile(userID: "1", username: "me", displayName: ""))
        client.failures = ["a": .actionFailed("nope"), "b": .actionFailed("nope"), "c": .actionFailed("nope")]
        var finishError: SocialError?
        runner.start(job([user("a"), user("b"), user("c"), user("d")]), client: client, policy: SafetyPreset.fast.policy,
                     onDone: { _ in }, onFinish: { _, error in finishError = error })
        await waitUntilDone(runner)
        XCTAssertTrue(client.acted.isEmpty)
        XCTAssertEqual(runner.failures.count, 3)
        if case .stopped(let reason) = runner.state {
            XCTAssertTrue(reason.contains("3 in a row"), reason)
        } else {
            XCTFail("expected a stop")
        }
        if case .actionFailed? = finishError {} else { XCTFail("expected actionFailed") }
    }

    func testStopsWhenAsked() async {
        let runner = BatchRunner(sleep: { _ in try await Task.sleep(nanoseconds: 5_000_000_000) })
        let client = FakeClient(profile: Profile(userID: "1", username: "me", displayName: ""))
        runner.start(job([user("a"), user("b")]), client: client, policy: SafetyPreset.fast.policy, onDone: { _ in }, onFinish: { _, _ in })
        for _ in 0..<200 {
            if case .waiting = runner.state { break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        runner.stop()
        await waitUntilDone(runner)
        XCTAssertEqual(client.acted.map(\.1), ["a"])
        XCTAssertEqual(runner.state, .stopped("Stopped after 1 of 2."))
        runner.dismiss()
        XCTAssertNil(runner.job)
    }
}

@MainActor
final class AppModelTests: XCTestCase {
    var client: FakeClient!

    func makeModel(root: URL = tempDir(), secrets: SecretStore = MemorySecretStore()) -> AppModel {
        let model = AppModel(
            store: FileStore(root: root),
            secrets: secrets,
            defaults: freshDefaults(),
            batch: BatchRunner(sleep: noSleep),
            makeClient: { [unowned self] _, _ in self.client }
        )
        model.preferences.safety = .careful
        return model
    }

    override func setUp() async throws {
        client = FakeClient(profile: Profile(userID: "1", username: "me", displayName: "Me", followerCount: 3, followingCount: 3))
    }

    func waitForSync(_ model: AppModel, _ id: String) async {
        for _ in 0..<500 where model.syncs[id]?.isRunning == true {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func testSignInSyncAndChanges() async throws {
        let secrets = MemorySecretStore()
        let root = tempDir()
        let model = makeModel(root: root, secrets: secrets)
        let account = try await model.signIn(platform: .instagram, cookies: client.cookies)
        XCTAssertEqual(account.id, "instagram-1")
        XCTAssertEqual(model.selectedAccountID, "instagram-1")
        XCTAssertNotNil(secrets.cookies(for: "instagram-1"))

        client.followerList = [user("a"), user("b"), user("c")]
        client.followingList = [user("b"), user("d")]
        model.sync(account.id)
        await waitForSync(model, account.id)
        XCTAssertEqual(model.syncs[account.id], .idle)
        XCTAssertEqual(model.relationships[account.id]?.notFollowingBack.map(\.id), ["d"])
        XCTAssertEqual(model.relationships[account.id]?.fans.map(\.id), ["a", "c"])
        XCTAssertNotNil(model.account(account.id)?.lastSyncedAt)

        client.followerList = [user("b"), user("c"), user("e")]
        model.sync(account.id)
        await waitForSync(model, account.id)
        XCTAssertEqual(model.relationships[account.id]?.newFollowers.map(\.id), ["e"])
        XCTAssertEqual(model.relationships[account.id]?.lostFollowers.map(\.id), ["a"])
        XCTAssertEqual(Set(model.events[account.id]?.map(\.kind) ?? []), [.gainedFollower, .lostFollower])

        // Everything comes back after a restart.
        let again = makeModel(root: root, secrets: secrets)
        XCTAssertEqual(again.accounts.map(\.id), ["instagram-1"])
        XCTAssertEqual(again.relationships["instagram-1"]?.lostFollowers.map(\.id), ["a"])
        XCTAssertEqual(again.events["instagram-1"]?.count, 2)
    }

    func testBatchUpdatesListsAndRespectsTheDailyLimit() async throws {
        let model = makeModel()
        let account = try await model.signIn(platform: .instagram, cookies: client.cookies)
        client.followerList = [user("a")]
        client.followingList = (0..<120).map { user("f\($0)") }
        model.sync(account.id)
        await waitForSync(model, account.id)
        XCTAssertEqual(model.relationships[account.id]?.notFollowingBack.count, 120)

        let targets = model.relationships[account.id]!.notFollowingBack
        try model.startBatch(.unfollow, users: targets, accountID: account.id)
        XCTAssertEqual(model.batch.job?.users.count, SafetyPreset.careful.policy.dailyLimit)
        XCTAssertEqual(model.batch.job?.leftForTomorrow, 20)
        for _ in 0..<1000 where model.batch.isActive {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertEqual(model.relationships[account.id]?.notFollowingBack.count, 20)
        XCTAssertEqual(model.actionsToday(account.id), 100)
        XCTAssertEqual(model.actionsLeftToday(account.id), 0)
        model.batch.dismiss()
        XCTAssertThrowsError(try model.startBatch(.unfollow, users: [user("f119")], accountID: account.id)) {
            XCTAssertEqual($0 as? AppModel.BatchRefusal, .limitReached(100))
        }
        // The change was written down, so it holds after a restart.
        XCTAssertEqual(model.store.loadSnapshots(account.id, last: 1).first?.following.count, 20)
    }

    func testExpiredSessionShowsAndBlocksActions() async throws {
        let model = makeModel()
        let account = try await model.signIn(platform: .instagram, cookies: client.cookies)
        client.failures = ["x": .sessionExpired]
        try model.startBatch(.removeFollower, users: [user("x"), user("y")], accountID: account.id)
        for _ in 0..<500 where model.batch.isActive {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertEqual(model.account(account.id)?.session, .expired)
        model.batch.dismiss()
        XCTAssertThrowsError(try model.startBatch(.unfollow, users: [user("y")], accountID: account.id))
        // Signing in again renews it.
        _ = try await model.signIn(platform: .instagram, cookies: client.cookies)
        XCTAssertEqual(model.account(account.id)?.session, .active)
    }

    func testImportThenSignInKeepsTheData() async throws {
        let model = makeModel()
        let followers = #"[{"string_list_data":[{"value":"anna"}]},{"string_list_data":[{"value":"ben"}]}]"#
        let following = #"{"relationships_following":[{"title":"ben","string_list_data":[{"href":"https://www.instagram.com/_u/ben"}]},{"title":"zed","string_list_data":[{"href":"https://www.instagram.com/_u/zed"}]}]}"#
        XCTAssertThrowsError(try model.importData(platform: .instagram, username: "", files: [("followers_1.json", Data(followers.utf8))]))
        let imported = try model.importData(platform: .instagram, username: "@Me", files: [
            ("followers_1.json", Data(followers.utf8)),
            ("following.json", Data(following.utf8)),
        ])
        XCTAssertEqual(imported.session, SessionState.none)
        XCTAssertFalse(imported.canAct)
        XCTAssertEqual(model.relationships[imported.id]?.notFollowingBack.map(\.username), ["zed"])
        XCTAssertThrowsError(try model.startBatch(.unfollow, users: [SocialUser(id: "u:zed", username: "zed")], accountID: imported.id))

        // Signing in to the same account takes the imported lists over.
        let live = try await model.signIn(platform: .instagram, cookies: client.cookies)
        XCTAssertEqual(model.accounts.map(\.id), [live.id])
        XCTAssertEqual(model.relationships[live.id]?.notFollowingBack.map(\.username), ["zed"])

        // The first live sync is compared with the download by name.
        client.followerList = [user("10", "anna"), user("11", "cara")]
        client.followingList = [user("11", "cara")]
        model.sync(live.id)
        await waitForSync(model, live.id)
        XCTAssertEqual(model.relationships[live.id]?.newFollowers.map(\.username), ["cara"])
        XCTAssertEqual(model.relationships[live.id]?.lostFollowers.map(\.username), ["ben"])
    }

    func testSignInAndSyncSurviveAnUnreadableProfile() async throws {
        let model = makeModel()
        client.profileError = .rateLimited(retryAfter: nil)
        let account = try await model.signIn(platform: .instagram, cookies: ["sessionid": "s", "ds_user_id": "9", "csrftoken": "c"])
        XCTAssertEqual(account.id, "instagram-9")
        XCTAssertEqual(account.session, .active)
        XCTAssertEqual(account.username, "")

        client.followerList = [user("a")]
        client.followingList = [user("a"), user("b")]
        model.sync(account.id)
        await waitForSync(model, account.id)
        XCTAssertEqual(model.syncs[account.id], .idle)
        XCTAssertEqual(model.relationships[account.id]?.notFollowingBack.map(\.id), ["b"])

        // Once the profile answers, the name fills in.
        client.profileError = nil
        model.sync(account.id)
        await waitForSync(model, account.id)
        XCTAssertEqual(model.account(account.id)?.username, "me")
    }

    func testSignInStillFailsOnADeadSession() async {
        let model = makeModel()
        client.profileError = .sessionExpired
        do {
            _ = try await model.signIn(platform: .instagram, cookies: client.cookies)
            XCTFail("expected a failure")
        } catch {
            XCTAssertEqual(error as? SocialError, .sessionExpired)
        }
        XCTAssertTrue(model.accounts.isEmpty)
    }

    func testKeepListAndRemoval() async throws {
        let model = makeModel()
        let account = try await model.signIn(platform: .x, cookies: ["auth_token": "a", "ct0": "c", "twid": "u%3D1"])
        let u = user("7")
        model.toggleKeep(u, in: account.id)
        XCTAssertTrue(model.isKept(u, in: account.id))
        model.toggleKeep(u, in: account.id)
        XCTAssertFalse(model.isKept(u, in: account.id))
        model.remove(account.id)
        XCTAssertTrue(model.accounts.isEmpty)
        XCTAssertNil(model.selectedAccountID)
        XCTAssertNil(model.secrets.cookies(for: account.id))
    }

    func testSyncWithoutSessionFails() {
        let model = makeModel()
        _ = try? model.importData(platform: .x, username: "me", files: [("follower.js", Data("window.YTD.follower.part0 = [{\"follower\":{\"accountId\":\"1\"}}]".utf8))])
        let id = model.accounts[0].id
        model.sync(id)
        if case .failed(let message)? = model.syncs[id] {
            XCTAssertTrue(message.contains("Sign in"))
        } else {
            XCTFail("expected a failure")
        }
    }

    func testMidnightTurnsOnDark() {
        let prefs = Preferences(defaults: freshDefaults())
        prefs.appearance = .light
        prefs.midnight = true
        XCTAssertEqual(prefs.appearance, .dark)
    }
}
