import Foundation
import Observation

/** Where an account's sync is. */
enum SyncStatus: Equatable {
    case idle
    case running(SyncProgress)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/** Lists that came back clearly shorter than the profile says they are, kept aside until the user decides about them. */
struct HeldSync: Equatable, Sendable {
    let snapshot: Snapshot
    let followersGap: Int?
    let followingGap: Int?
    /** "310 of your 500 followers" */
    let summary: String
}

/**
 * The app's state: the accounts, their latest lists and what changed, syncs
 * and batches. Views read it; everything that changes it goes through here.
 */
@MainActor
@Observable
final class AppModel {
    typealias ClientFactory = (Platform, [String: String]) throws -> SocialClient

    private(set) var accounts: [Account] = []
    var selectedAccountID: String? {
        didSet { defaults.set(selectedAccountID, forKey: "selectedAccount") }
    }
    private(set) var snapshots: [String: Snapshot] = [:]
    private(set) var relationships: [String: Relationships] = [:]
    private(set) var events: [String: [ChangeEvent]] = [:]
    private(set) var keepLists: [String: Set<String>] = [:]
    private(set) var syncs: [String: SyncStatus] = [:]
    private(set) var held: [String: HeldSync] = [:]
    private(set) var ledger: DailyLedger
    let batch: BatchRunner
    let preferences: Preferences

    @ObservationIgnored private var previous: [String: Snapshot] = [:]
    @ObservationIgnored private var syncTasks: [String: Task<Void, Never>] = [:]
    /** People unfollowed or removed since the last sync began, who may still be on the lists it reads. */
    @ObservationIgnored private var acted: [String: [BatchAction: [SocialUser]]] = [:]
    @ObservationIgnored let store: FileStore
    @ObservationIgnored let secrets: SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let makeClient: ClientFactory

    init(
        store: FileStore = FileStore(root: FileStore.defaultRoot()),
        secrets: SecretStore,
        defaults: UserDefaults = .standard,
        preferences: Preferences? = nil,
        batch: BatchRunner? = nil,
        makeClient: @escaping ClientFactory = AppModel.liveClient
    ) {
        self.store = store
        self.secrets = secrets
        self.defaults = defaults
        self.preferences = preferences ?? Preferences(defaults: defaults)
        self.batch = batch ?? BatchRunner()
        self.makeClient = makeClient
        self.ledger = store.loadLedger()
        accounts = store.loadAccounts()
        store.moveOldAccountFolders(accounts.map(\.id))
        for account in accounts { loadData(for: account.id) }
        let saved = defaults.string(forKey: "selectedAccount")
        selectedAccountID = accounts.contains { $0.id == saved } ? saved : accounts.first?.id
    }

    nonisolated static func liveClient(_ platform: Platform, _ cookies: [String: String]) throws -> SocialClient {
        switch platform {
        case .instagram: return try InstagramClient(cookies: cookies)
        case .x: return try XClient(cookies: cookies)
        }
    }

    private func loadData(for id: String) {
        let saved = store.loadSnapshots(id, last: 2)
        if let latest = saved.last {
            let before = saved.count > 1 ? saved[saved.count - 2] : nil
            snapshots[id] = latest
            previous[id] = before
            relationships[id] = Relationships(snapshot: latest, previous: before)
        }
        events[id] = store.loadEvents(id)
        keepLists[id] = store.loadKeepList(id)
        linkKept(id, with: snapshots[id])
    }

    // MARK: - Accounts

    var selectedAccount: Account? {
        accounts.first { $0.id == selectedAccountID } ?? accounts.first
    }

    func account(_ id: String) -> Account? {
        accounts.first { $0.id == id }
    }

    private func update(_ id: String, _ change: (inout Account) -> Void) {
        guard let i = accounts.firstIndex(where: { $0.id == id }) else { return }
        change(&accounts[i])
        store.saveAccounts(accounts)
    }

    /**
     * Takes the cookies of a fresh sign-in, asks the platform who that is, and
     * adds the account (or renews the session of one already here).
     */
    @discardableResult
    func signIn(platform: Platform, cookies: [String: String]) async throws -> Account {
        guard let userID = platform.userID(fromCookies: cookies) else { throw SocialError.sessionExpired }
        let client = try makeClient(platform, cookies)
        // The sign-in itself worked once the cookies are there. If the profile
        // can't be read just now, the account is added anyway and the next
        // sync fills in the name.
        let profile = try await profileIfPossible(client) ?? Profile(userID: userID, username: "", displayName: "")
        let id = "\(platform.rawValue)-\(profile.userID)"
        secrets.setCookies(client.cookies, for: id)
        if account(id) != nil {
            update(id) {
                if !profile.username.isEmpty { $0.username = profile.username }
                if !profile.displayName.isEmpty { $0.displayName = profile.displayName }
                $0.avatarURL = profile.avatarURL ?? $0.avatarURL
                $0.followerCount = profile.followerCount ?? $0.followerCount
                $0.followingCount = profile.followingCount ?? $0.followingCount
                $0.session = .active
            }
        } else {
            let account = Account(
                platform: platform,
                userID: profile.userID,
                username: profile.username,
                displayName: profile.displayName,
                avatarURL: profile.avatarURL,
                followerCount: profile.followerCount,
                followingCount: profile.followingCount,
                addedAt: Date(),
                lastSyncedAt: nil,
                session: .active
            )
            accounts.append(account)
            store.saveAccounts(accounts)
            adoptImportedData(into: account)
        }
        if case .failed = syncs[id] { syncs[id] = .idle }
        selectedAccountID = id
        return account(id)!
    }

    /** The profile, or nil when it can't be read for any reason but a dead session. */
    private func profileIfPossible(_ client: SocialClient) async throws -> Profile? {
        do {
            return try await client.profile()
        } catch let error as SocialError where error == .sessionExpired || error == .challengeRequired {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /** A data download imported before signing in becomes the new account's first snapshot. */
    private func adoptImportedData(into account: Account) {
        let key = account.username.lowercased()
        guard !key.isEmpty, let imported = accounts.first(where: {
            $0.platform == account.platform && $0.session == .none && $0.username.lowercased() == key && $0.id != account.id
        }) else { return }
        if let snapshot = snapshots[imported.id] {
            store.appendSnapshot(snapshot, for: account.id)
            snapshots[account.id] = snapshot
            relationships[account.id] = Relationships(snapshot: snapshot, previous: nil)
        }
        if let kept = keepLists[imported.id], !kept.isEmpty {
            let all = kept.union(keepLists[account.id] ?? [])
            keepLists[account.id] = all
            store.saveKeepList(all, for: account.id)
        }
        remove(imported.id)
    }

    func remove(_ id: String) {
        syncTasks[id]?.cancel()
        syncTasks[id] = nil
        secrets.deleteCookies(for: id)
        store.deleteAccountData(id)
        accounts.removeAll { $0.id == id }
        store.saveAccounts(accounts)
        snapshots[id] = nil
        previous[id] = nil
        relationships[id] = nil
        events[id] = nil
        keepLists[id] = nil
        syncs[id] = nil
        held[id] = nil
        acted[id] = nil
        if selectedAccountID == id { selectedAccountID = accounts.first?.id }
    }

    func deleteEverything() {
        for task in syncTasks.values { task.cancel() }
        syncTasks = [:]
        batch.stop()
        secrets.deleteAll()
        store.deleteEverything()
        accounts = []
        snapshots = [:]
        previous = [:]
        relationships = [:]
        events = [:]
        keepLists = [:]
        syncs = [:]
        held = [:]
        acted = [:]
        ledger = DailyLedger()
        selectedAccountID = nil
    }

    private func markExpired(_ id: String) {
        update(id) { $0.session = .expired }
    }

    // MARK: - Sync

    func sync(_ id: String) {
        guard syncTasks[id] == nil, let account = account(id) else { return }
        guard account.canAct, let cookies = secrets.cookies(for: id) else {
            syncs[id] = .failed(account.session == .none
                ? "Sign in to \(account.platform.name) to sync this account."
                : SocialError.sessionExpired.localizedDescription)
            return
        }
        syncs[id] = .running(SyncProgress(phase: .profile, loaded: 0, expected: nil))
        held[id] = nil
        acted[id] = nil
        syncTasks[id] = Task { [weak self] in
            await self?.runSync(id: id, platform: account.platform, cookies: cookies)
            self?.syncTasks[id] = nil
        }
    }

    func cancelSync(_ id: String) {
        syncTasks[id]?.cancel()
    }

    private func runSync(id: String, platform: Platform, cookies: [String: String]) async {
        let report: @Sendable (SyncProgress) -> Void = { progress in
            Task { @MainActor [weak self] in
                guard let self, self.syncs[id]?.isRunning == true else { return }
                self.syncs[id] = .running(progress)
            }
        }
        var client: SocialClient?
        do {
            let c = try makeClient(platform, cookies)
            client = c
            // The lists are what matter; a profile that can't be read just now doesn't stop them.
            let profile = try await profileIfPossible(c)
            if let profile {
                update(id) {
                    if !profile.username.isEmpty { $0.username = profile.username }
                    $0.displayName = profile.displayName.isEmpty ? $0.displayName : profile.displayName
                    $0.avatarURL = profile.avatarURL ?? $0.avatarURL
                    $0.followerCount = profile.followerCount ?? $0.followerCount
                    $0.followingCount = profile.followingCount ?? $0.followingCount
                }
            }
            let expected = account(id)
            let followers = try await c.followers(expected: expected?.followerCount, progress: report)
            let following = try await c.following(expected: expected?.followingCount, progress: report)
            try Task.checkCancellation()
            let snapshot = Snapshot(takenAt: Date(), source: .live, followers: followers, following: following)
            if let short = checked(snapshot, against: profile, for: id) {
                held[id] = short
            } else {
                accept(snapshot, followersGap: profile?.followerCount.map { $0 - followers.count },
                       followingGap: profile?.followingCount.map { $0 - following.count }, for: id)
            }
            syncs[id] = .idle
        } catch is CancellationError {
            syncs[id] = .idle
        } catch let error as SocialError {
            if error == .sessionExpired || error == .challengeRequired { markExpired(id) }
            syncs[id] = .failed(error.localizedDescription)
        } catch {
            syncs[id] = .failed(error.localizedDescription)
        }
        if let client, account(id)?.session == .active {
            secrets.setCookies(client.cookies, for: id)
        }
    }

    /**
     * Whether the lists are as long as they should be: as the profile says,
     * or, when it couldn't be read, about as long as last time. Lists that
     * are clearly short are handed back instead of being believed.
     */
    private func checked(_ snapshot: Snapshot, against profile: Profile?, for id: String) -> HeldSync? {
        let last = snapshots[id].flatMap { $0.source == .live ? $0 : nil }
        let mine = self.account(id)
        let done = acted[id] ?? [:]
        func short(_ loaded: Int, count: Int?, last: Int?, usualGap: Int?, acted: Int) -> Int? {
            guard let expected = count.map({ max(0, $0 - acted) }) ?? last else { return nil }
            return ListCheck.isShort(loaded: loaded, expected: expected, usualGap: count == nil ? nil : usualGap) ? expected : nil
        }
        let followers = short(snapshot.followers.count, count: profile?.followerCount, last: last?.followers.count,
                              usualGap: mine?.followersGap, acted: done[.removeFollower]?.count ?? 0)
        let following = short(snapshot.following.count, count: profile?.followingCount, last: last?.following.count,
                              usualGap: mine?.followingGap, acted: done[.unfollow]?.count ?? 0)
        guard followers != nil || following != nil else { return nil }
        let parts = [
            followers.map { "\(snapshot.followers.count.formatted()) of your \($0.formatted()) followers" },
            following.map { "\(snapshot.following.count.formatted()) of the \($0.formatted()) people you follow" },
        ].compactMap { $0 }
        return HeldSync(
            snapshot: snapshot,
            followersGap: profile?.followerCount.map { $0 - snapshot.followers.count },
            followingGap: profile?.followingCount.map { $0 - snapshot.following.count },
            summary: parts.joined(separator: " and ")
        )
    }

    /** Takes the lists of a sync over as the account's current ones. */
    private func accept(_ snapshot: Snapshot, followersGap: Int?, followingGap: Int?, for id: String) {
        var lists = snapshot
        // Someone unfollowed or removed while the lists were loading can still be on them.
        lists.drop(acted[id]?[.removeFollower] ?? [], from: .followers)
        lists.drop(acted[id]?[.unfollow] ?? [], from: .following)
        record(lists, for: id)
        update(id) {
            $0.lastSyncedAt = Date()
            $0.followersGap = followersGap ?? $0.followersGap
            $0.followingGap = followingGap ?? $0.followingGap
        }
    }

    /** The user says the short lists are right after all: hidden or deactivated accounts, say. */
    func useHeldSync(_ id: String) {
        guard let lists = held[id], account(id) != nil else { return }
        held[id] = nil
        accept(lists.snapshot, followersGap: lists.followersGap, followingGap: lists.followingGap, for: id)
    }

    /** Makes a snapshot the latest, noting who started and stopped following since the one before. */
    func record(_ snapshot: Snapshot, for id: String) {
        let before = snapshots[id]
        linkKept(id, with: before)
        linkKept(id, with: snapshot)
        if let before {
            let diff = Relationships.diff(old: before, new: snapshot)
            let now = snapshot.takenAt
            let added = diff.gained.map { ChangeEvent(kind: .gainedFollower, user: $0, date: now) }
                + diff.lost.map { ChangeEvent(kind: .lostFollower, user: $0, date: now) }
            if !added.isEmpty {
                let all = added + (events[id] ?? [])
                events[id] = Array(all.prefix(FileStore.eventsKept))
                store.saveEvents(events[id] ?? [], for: id)
            }
        }
        store.appendSnapshot(snapshot, for: id)
        previous[id] = before
        snapshots[id] = snapshot
        relationships[id] = Relationships(snapshot: snapshot, previous: before)
    }

    // MARK: - Import

    /**
     * Reads the follower files of a data download into an account: the
     * selected one when it's on the same platform with the same name, any
     * other account by that name, or a new one known only from the files.
     */
    @discardableResult
    func importData(platform: Platform, username: String, files: [(name: String, data: Data)]) throws -> Account {
        let lists = try DataImport.read(files: files, platform: platform)
        let name = username.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        let key = name.lowercased()
        var target = accounts.first { $0.platform == platform && !key.isEmpty && $0.username.lowercased() == key }
        if target == nil, key.isEmpty, let selected = selectedAccount, selected.platform == platform {
            target = selected
        }
        if target == nil {
            guard !key.isEmpty else { throw ImportError.needsUsername }
            let account = Account(
                platform: platform,
                userID: "import:\(key)",
                username: name,
                displayName: "",
                avatarURL: nil,
                followerCount: nil,
                followingCount: nil,
                addedAt: Date(),
                lastSyncedAt: nil,
                session: .none
            )
            accounts.append(account)
            store.saveAccounts(accounts)
            target = account
        }
        let account = target!
        let base = snapshots[account.id]
        let snapshot = Snapshot(
            takenAt: Date(),
            source: .imported,
            followers: lists.followers ?? base?.followers ?? [],
            following: lists.following ?? base?.following ?? []
        )
        held[account.id] = nil
        record(snapshot, for: account.id)
        update(account.id) {
            if let f = lists.followers { $0.followerCount = f.count }
            if let f = lists.following { $0.followingCount = f.count }
            $0.lastSyncedAt = Date()
        }
        selectedAccountID = account.id
        return self.account(account.id)!
    }

    enum ImportError: Error, LocalizedError {
        case needsUsername
        var errorDescription: String? { "Enter the username of the account the files belong to." }
    }

    // MARK: - Other people's lists

    enum BrowseRefusal: Error, LocalizedError, Equatable {
        case notSignedIn(Platform)
        var errorDescription: String? {
            switch self {
            case .notSignedIn(let platform): return "Sign in to \(platform.name) to look through other people's followers and following."
            }
        }
    }

    /** Someone's followers and following, read with this account's sign-in. */
    func browser(for person: SocialUser, accountID id: String, sleep: @escaping Sleeper = realSleeper) throws -> PersonBrowser {
        guard let account = account(id), account.canAct, let cookies = secrets.cookies(for: id) else {
            throw BrowseRefusal.notSignedIn(account(id)?.platform ?? .instagram)
        }
        let client = try makeClient(account.platform, cookies)
        return PersonBrowser(person: person, platform: account.platform, client: client, sleep: sleep) { [weak self] cookies in
            guard let self, self.account(id)?.session == .active else { return }
            self.secrets.setCookies(cookies, for: id)
        }
    }

    // MARK: - Keep list

    /**
     * People on the keep list are never picked by "Select all". They're on it
     * by id and by name: a data download has names only, a sync has both.
     */
    func isKept(_ user: SocialUser, in id: String) -> Bool {
        guard let set = keepLists[id], !set.isEmpty else { return false }
        return set.contains(user.id) || (user.nameID.map { set.contains($0) } ?? false)
    }

    func toggleKeep(_ user: SocialUser, in id: String) {
        var set = keepLists[id] ?? []
        let both = Set([user.id, user.nameID].compactMap { $0 })
        if isKept(user, in: id) { set.subtract(both) } else { set.formUnion(both) }
        keepLists[id] = set
        store.saveKeepList(set, for: id)
    }

    /** Notes the name of everyone kept by id, and the id of everyone kept by name, as far as these lists tell. */
    private func linkKept(_ id: String, with snapshot: Snapshot?) {
        guard let snapshot, let kept = keepLists[id], !kept.isEmpty else { return }
        var set = kept
        for list in [snapshot.followers, snapshot.following] {
            for user in list {
                guard let name = user.nameID, set.contains(user.id) || set.contains(name) else { continue }
                set.insert(user.id)
                set.insert(name)
            }
        }
        guard set != kept else { return }
        keepLists[id] = set
        store.saveKeepList(set, for: id)
    }

    // MARK: - Batches

    func actionsLeftToday(_ id: String) -> Int {
        ledger.remaining(for: id, limit: preferences.safety.policy.dailyLimit)
    }

    func actionsToday(_ id: String) -> Int {
        ledger.count(for: id)
    }

    enum BatchRefusal: Error, LocalizedError, Equatable {
        case notSignedIn
        case busy
        case limitReached(Int)
        case nothingSelected

        var errorDescription: String? {
            switch self {
            case .notSignedIn: return "Sign in to this account first: imported data can be viewed and exported, but not acted on."
            case .busy: return "Another batch is still running."
            case .limitReached(let limit): return "Today's limit of \(limit) is used up for this account. It resets at midnight; you can raise it in Settings → Safety."
            case .nothingSelected: return "Nobody is selected."
            }
        }
    }

    /** Starts unfollowing or removing people, as many as today's limit allows. */
    func startBatch(_ action: BatchAction, users: [SocialUser], accountID id: String) throws {
        guard let account = account(id), account.canAct, let cookies = secrets.cookies(for: id) else { throw BatchRefusal.notSignedIn }
        guard !batch.isActive else { throw BatchRefusal.busy }
        guard !users.isEmpty else { throw BatchRefusal.nothingSelected }
        let policy = preferences.safety.policy
        let left = actionsLeftToday(id)
        guard left > 0 else { throw BatchRefusal.limitReached(policy.dailyLimit) }
        let todo = Array(users.prefix(left))
        let client = try makeClient(account.platform, cookies)
        let job = BatchRunner.Job(action: action, accountID: id, platform: account.platform, users: todo, leftForTomorrow: users.count - todo.count)
        batch.start(job, client: client, policy: policy, onDone: { [weak self] user in
            self?.applied(action, to: user, accountID: id)
        }, onFinish: { [weak self] cookies, error in
            guard let self, self.account(id) != nil else { return }
            if error == .sessionExpired || error == .challengeRequired {
                self.markExpired(id)
            } else {
                self.secrets.setCookies(cookies, for: id)
            }
            self.saveAfterActions(id)
        })
    }

    /** After a success: count it, and take the person off the list it changed. */
    private func applied(_ action: BatchAction, to user: SocialUser, accountID id: String) {
        ledger.record(id)
        guard var snapshot = snapshots[id] else { return }
        acted[id, default: [:]][action, default: []].append(user)
        switch action {
        case .unfollow:
            snapshot.drop([user], from: .following)
            update(id) { $0.followingCount = $0.followingCount.map { max(0, $0 - 1) } }
        case .removeFollower:
            snapshot.drop([user], from: .followers)
            // Off the lists before too: who was removed isn't a follower who left.
            previous[id]?.drop([user], from: .followers)
            update(id) { $0.followerCount = $0.followerCount.map { max(0, $0 - 1) } }
        }
        snapshots[id] = snapshot
        relationships[id] = Relationships(snapshot: snapshot, previous: previous[id])
        // Saved every few, and always at the end, so a long batch isn't rewriting big files every few seconds.
        if batch.done.count % 5 == 0 { saveAfterActions(id) }
    }

    private func saveAfterActions(_ id: String) {
        if let snapshot = snapshots[id] { store.replaceLatestSnapshot(snapshot, for: id) }
        if let before = previous[id] { store.replacePreviousSnapshot(before, for: id) }
        store.saveLedger(ledger)
    }
}
