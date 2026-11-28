import Foundation
import Observation

/**
 * Someone else's followers and following, to look through, select from and
 * export. Lists load in stretches (a couple of hundred people at a time, at
 * the same gentle pace as a sync), since some accounts have millions; "Load
 * all" keeps going until the end or until stopped.
 */
@MainActor
@Observable
final class PersonBrowser {
    struct Listing: Equatable {
        var users: [SocialUser] = []
        /** Where the next stretch starts; nil before the first and after the last. */
        var next: String?
        var started = false
        var finished = false
        var loading = false
        /** People loaded so far in the stretch under way, for the progress line. */
        var loadingCount = 0
        var error: String?
    }

    /** People per "Load more". */
    static let stretch = 200

    let person: SocialUser
    let platform: Platform
    private(set) var profile: Profile?
    private(set) var listings: [ListSide: Listing] = [.followers: Listing(), .following: Listing()]

    @ObservationIgnored private let client: SocialClient
    @ObservationIgnored private let sleep: Sleeper
    @ObservationIgnored private let onCookies: ([String: String]) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var resolvedID: String?

    init(person: SocialUser, platform: Platform, client: SocialClient, sleep: @escaping Sleeper = realSleeper,
         onCookies: @escaping ([String: String]) -> Void = { _ in }) {
        self.person = person
        self.platform = platform
        self.client = client
        self.sleep = sleep
        self.onCookies = onCookies
    }

    func listing(_ side: ListSide) -> Listing { listings[side] ?? Listing() }

    var isLoading: Bool { listings.values.contains { $0.loading } }

    /** What the profile says the list holds, when known. */
    func expected(_ side: ListSide) -> Int? {
        side == .followers ? profile?.followerCount : profile?.followingCount
    }

    /** Loads the first stretch, once. */
    func start(_ side: ListSide) {
        guard !listing(side).started else { return }
        load(side)
    }

    /** The next stretch, or (with `all`) everything that's left. */
    func load(_ side: ListSide, all: Bool = false) {
        guard task == nil, !listing(side).finished else { return }
        listings[side]?.started = true
        listings[side]?.loading = true
        listings[side]?.loadingCount = 0
        listings[side]?.error = nil
        task = Task { [weak self] in
            await self?.run(side, all: all)
            self?.task = nil
        }
    }

    func stop() {
        task?.cancel()
    }

    private func run(_ side: ListSide, all: Bool) async {
        do {
            let id = try await personID()
            var first = true
            repeat {
                if !first { try await sleep(randomDelay(1.5...3.5)) }
                first = false
                let current = listing(side)
                let chunk = try await client.list(side, of: id, after: current.next, upTo: Self.stretch) { [weak self] count in
                    Task { @MainActor in
                        guard let self, self.listing(side).loading else { return }
                        self.listings[side]?.loadingCount = count
                    }
                }
                var updated = listing(side)
                var seen = Set(updated.users.map(\.id))
                updated.users += chunk.users.filter { seen.insert($0.id).inserted }
                updated.next = chunk.next
                updated.finished = chunk.next == nil
                updated.loadingCount = 0
                listings[side] = updated
            } while all && !listing(side).finished && !Task.isCancelled
        } catch is CancellationError {
            // Stopped: what's loaded stays, and "Load more" carries on from there.
        } catch {
            listings[side]?.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        listings[side]?.loading = false
        listings[side]?.loadingCount = 0
        onCookies(client.cookies)
    }

    /** The platform's id for the person, and their profile on the way (for the counts). */
    private func personID() async throws -> String {
        if let resolvedID { return resolvedID }
        do {
            let found = try await client.lookup(person)
            profile = found
            resolvedID = found.userID
            return found.userID
        } catch let error as SocialError where error == .sessionExpired || error == .challengeRequired {
            throw error
        } catch {
            // Without the profile there are no counts, but the lists still load by id.
            guard !person.id.hasPrefix("u:") else { throw error }
            resolvedID = person.id
            return person.id
        }
    }
}
