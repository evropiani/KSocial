import Foundation

/** The lists KSocial shows for an account. */
enum ListKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case followers
    case following
    case notFollowingBack
    case fans
    case mutuals
    case newFollowers
    case lostFollowers

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followers: return "Followers"
        case .following: return "Following"
        case .notFollowingBack: return "Not following back"
        case .fans: return "Fans"
        case .mutuals: return "Mutuals"
        case .newFollowers: return "New followers"
        case .lostFollowers: return "Lost followers"
        }
    }

    var explanation: String {
        switch self {
        case .followers: return "Everyone who follows you."
        case .following: return "Everyone you follow."
        case .notFollowingBack: return "People you follow who don't follow you back."
        case .fans: return "People who follow you that you don't follow back."
        case .mutuals: return "You follow each other."
        case .newFollowers: return "Started following you since the sync before last."
        case .lostFollowers: return "Stopped following you since the sync before last."
        }
    }

    var systemImage: String {
        switch self {
        case .followers: return "person.2"
        case .following: return "person.badge.plus"
        case .notFollowingBack: return "person.crop.circle.badge.xmark"
        case .fans: return "heart"
        case .mutuals: return "arrow.left.arrow.right"
        case .newFollowers: return "arrow.up.right"
        case .lostFollowers: return "arrow.down.right"
        }
    }

    /** What a batch on this list does. Lost followers no longer follow you, so the useful thing is to unfollow them back. */
    var batchAction: BatchAction {
        switch self {
        case .followers, .fans, .newFollowers: return .removeFollower
        case .following, .notFollowingBack, .mutuals, .lostFollowers: return .unfollow
        }
    }

    /** For file names. */
    var slug: String {
        switch self {
        case .followers: return "followers"
        case .following: return "following"
        case .notFollowingBack: return "not-following-back"
        case .fans: return "fans"
        case .mutuals: return "mutuals"
        case .newFollowers: return "new-followers"
        case .lostFollowers: return "lost-followers"
        }
    }
}

/**
 * Everything one snapshot says, worked out once: who doesn't follow back,
 * who you don't follow back, and (against the snapshot before it) who came
 * and who went.
 */
struct Relationships: Sendable {
    let followers: [SocialUser]
    let following: [SocialUser]
    let notFollowingBack: [SocialUser]
    let fans: [SocialUser]
    let mutuals: [SocialUser]
    let newFollowers: [SocialUser]
    let lostFollowers: [SocialUser]
    private let followerKeys: Set<String>
    private let followingKeys: Set<String>
    private let byName: Bool

    init(snapshot: Snapshot, previous: Snapshot?) {
        let byName = Relationships.matchesByName(snapshot)
        self.byName = byName
        func key(_ u: SocialUser) -> String { Relationships.key(u, byName: byName) }
        followers = snapshot.followers
        following = snapshot.following
        let followerKeys = Set(snapshot.followers.map(key))
        let followingKeys = Set(snapshot.following.map(key))
        self.followerKeys = followerKeys
        self.followingKeys = followingKeys
        notFollowingBack = snapshot.following.filter { !followerKeys.contains(key($0)) }
        fans = snapshot.followers.filter { !followingKeys.contains(key($0)) }
        mutuals = snapshot.following.filter { followerKeys.contains(key($0)) }
        if let previous {
            let diff = Relationships.diff(old: previous, new: snapshot)
            newFollowers = diff.gained
            lostFollowers = diff.lost
        } else {
            newFollowers = []
            lostFollowers = []
        }
    }

    func users(_ kind: ListKind) -> [SocialUser] {
        switch kind {
        case .followers: return followers
        case .following: return following
        case .notFollowingBack: return notFollowingBack
        case .fans: return fans
        case .mutuals: return mutuals
        case .newFollowers: return newFollowers
        case .lostFollowers: return lostFollowers
        }
    }

    func count(_ kind: ListKind) -> Int { users(kind).count }

    func followsYou(_ user: SocialUser) -> Bool { followerKeys.contains(Relationships.key(user, byName: byName)) }
    func youFollow(_ user: SocialUser) -> Bool { followingKeys.contains(Relationships.key(user, byName: byName)) }

    /**
     * Ids are stable across renames, so people are matched by id. An Instagram
     * data download has names only (ids "u:<name>"), so wherever one is
     * involved people are matched by name instead.
     */
    static func matchesByName(_ snapshots: Snapshot?...) -> Bool {
        snapshots.contains { s in
            guard let s else { return false }
            return s.followers.contains { $0.id.hasPrefix("u:") } || s.following.contains { $0.id.hasPrefix("u:") }
        }
    }

    static func key(_ u: SocialUser, byName: Bool) -> String {
        byName ? u.nameID ?? u.id : u.id
    }

    /** Followers gained and lost between two snapshots. */
    static func diff(old: Snapshot, new: Snapshot) -> (gained: [SocialUser], lost: [SocialUser]) {
        let byName = matchesByName(old, new)
        let oldKeys = Set(old.followers.map { key($0, byName: byName) })
        let newKeys = Set(new.followers.map { key($0, byName: byName) })
        let gained = new.followers.filter { !oldKeys.contains(key($0, byName: byName)) }
        let lost = old.followers.filter { !newKeys.contains(key($0, byName: byName)) }
        return (gained, lost)
    }
}

/**
 * Whether a list that was read is the whole list, going by how many people
 * the profile says are on it. Instagram and X now and then answer with an
 * empty or cut-off list as if that were all; taken at face value, everyone
 * missing would look like they had left.
 */
enum ListCheck {
    /**
     * How many people may be missing without anything being wrong. The lists
     * leave out deactivated and hidden accounts that the profile still counts,
     * so there's always a little room: a tenth at first, and once an account's
     * usual gap is known, that gap and a few more.
     */
    static func allowance(expected: Int, usualGap: Int?) -> Int {
        guard let usualGap else { return max(3, expected / 10) }
        return max(0, usualGap) + max(3, expected / 50)
    }

    static func isShort(loaded: Int, expected: Int, usualGap: Int?) -> Bool {
        guard expected > loaded else { return false }
        // Nobody at all is only believable when that's what it was before.
        if loaded == 0 { return expected > max(0, usualGap ?? 0) }
        return expected - loaded > allowance(expected: expected, usualGap: usualGap)
    }
}

/** How a list is ordered on screen. */
enum ListSort: String, CaseIterable, Codable, Identifiable, Sendable {
    /** As the platform returns them: most recent first. */
    case recent
    case nameAscending
    case nameDescending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recent: return "Most recent"
        case .nameAscending: return "Name A–Z"
        case .nameDescending: return "Name Z–A"
        }
    }
}

enum UserFilter {
    /** The users matching a search, an order and the verified switch. */
    static func apply(_ users: [SocialUser], search: String, sort: ListSort, hideVerified: Bool) -> [SocialUser] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = users
        if hideVerified { out = out.filter { !$0.isVerified } }
        if !q.isEmpty {
            let bare = q.hasPrefix("@") ? String(q.dropFirst()) : q
            out = out.filter { $0.username.lowercased().contains(bare) || $0.displayName.lowercased().contains(q) }
        }
        switch sort {
        case .recent: break
        case .nameAscending: out.sort { $0.usernameKey.localizedStandardCompare($1.usernameKey) == .orderedAscending }
        case .nameDescending: out.sort { $0.usernameKey.localizedStandardCompare($1.usernameKey) == .orderedDescending }
        }
        return out
    }
}
