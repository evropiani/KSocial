import Foundation

/** The networks KSocial tracks. */
enum Platform: String, Codable, CaseIterable, Identifiable, Sendable {
    case instagram
    case x

    var id: String { rawValue }

    var name: String {
        switch self {
        case .instagram: return "Instagram"
        case .x: return "X"
        }
    }

    /** Where the in-app sign-in starts. */
    var loginURL: URL {
        switch self {
        case .instagram: return URL(string: "https://www.instagram.com/accounts/login/")!
        case .x: return URL(string: "https://x.com/i/flow/login")!
        }
    }

    /** The cookies a signed-in web session always has. */
    var requiredCookies: [String] {
        switch self {
        case .instagram: return ["sessionid", "ds_user_id", "csrftoken"]
        case .x: return ["auth_token", "ct0", "twid"]
        }
    }

    /** Whether a cookie from this domain belongs to the platform's web session. */
    func ownsCookieDomain(_ domain: String) -> Bool {
        let d = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch self {
        case .instagram: return d == "instagram.com" || d.hasSuffix(".instagram.com")
        case .x: return d == "x.com" || d.hasSuffix(".x.com")
        }
    }

    /** The signed-in user's id, read from the session cookies. */
    func userID(fromCookies cookies: [String: String]) -> String? {
        switch self {
        case .instagram:
            guard let id = cookies["ds_user_id"], !id.isEmpty else { return nil }
            return id
        case .x:
            // twid is "u=123", percent-encoded and sometimes quoted.
            guard var twid = cookies["twid"] else { return nil }
            twid = twid.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            twid = twid.removingPercentEncoding ?? twid
            guard twid.hasPrefix("u=") else { return nil }
            let id = String(twid.dropFirst(2))
            return id.isEmpty ? nil : id
        }
    }

    func profileURL(for user: SocialUser) -> URL? {
        switch self {
        case .instagram:
            guard !user.username.isEmpty else { return nil }
            return URL(string: "https://www.instagram.com/\(user.username)/")
        case .x:
            if !user.username.isEmpty { return URL(string: "https://x.com/\(user.username)") }
            return URL(string: "https://x.com/i/user/\(user.id)")
        }
    }
}

/** Someone on the other side of a follow. */
struct SocialUser: Codable, Hashable, Identifiable, Sendable {
    /** The platform's user id, or "u:<username>" when only the name is known. */
    var id: String
    var username: String
    var displayName: String
    var avatarURL: URL?
    var isVerified: Bool
    var isPrivate: Bool

    init(id: String, username: String, displayName: String = "", avatarURL: URL? = nil, isVerified: Bool = false, isPrivate: Bool = false) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.isVerified = isVerified
        self.isPrivate = isPrivate
    }

    /** What to call them: the handle, or the id when the handle is unknown. */
    var handle: String { username.isEmpty ? "id \(id)" : "@\(username)" }

    /** The name to show first. */
    var title: String { displayName.isEmpty ? (username.isEmpty ? "User \(id)" : username) : displayName }

    /** For matching across snapshots when ids may come from different sources. */
    var usernameKey: String { username.lowercased() }

    /** The id someone has when only the name is known, as in an Instagram data download. */
    var nameID: String? { username.isEmpty ? nil : "u:" + usernameKey }
}

/** Where a snapshot's lists came from. */
enum SnapshotSource: String, Codable, Sendable {
    /** Read from the platform with the signed-in session. */
    case live
    /** Read from a data download (Instagram's "Download your information", X's archive). */
    case imported
}

/** Both lists of one account at one moment. */
struct Snapshot: Codable, Sendable, Equatable {
    var takenAt: Date
    var source: SnapshotSource
    var followers: [SocialUser]
    var following: [SocialUser]
}

extension Snapshot {
    /** Takes people off one of the lists, whether it knows them by id or by name. */
    mutating func drop(_ people: [SocialUser], from side: ListSide) {
        guard !people.isEmpty else { return }
        let ids = Set(people.map(\.id))
        let names = Set(people.compactMap(\.nameID))
        let isGone: (SocialUser) -> Bool = { u in
            ids.contains(u.id) || (u.nameID.map { names.contains($0) } ?? false)
        }
        switch side {
        case .followers: followers.removeAll(where: isGone)
        case .following: following.removeAll(where: isGone)
        }
    }
}

/** Whether KSocial can act for an account. */
enum SessionState: String, Codable, Sendable {
    /** Signed in: it can sync, unfollow and remove followers. */
    case active
    /** Was signed in, but the platform no longer accepts the session. */
    case expired
    /** Only imported data; nothing to act with. */
    case none
}

/** One of the user's own accounts. */
struct Account: Codable, Identifiable, Hashable, Sendable {
    var platform: Platform
    /** The platform's id, or "import:<username>" for an account known only from a data download. */
    var userID: String
    var username: String
    var displayName: String
    var avatarURL: URL?
    var followerCount: Int?
    var followingCount: Int?
    var addedAt: Date
    var lastSyncedAt: Date?
    var session: SessionState
    /** How many people the lists of the last sync were short of the profile's counts: deactivated and hidden accounts, as a rule. */
    var followersGap: Int?
    var followingGap: Int?

    var id: String { "\(platform.rawValue)-\(userID)" }
    var handle: String { username.isEmpty ? platform.name : "@\(username)" }
    var canAct: Bool { session == .active }
}

/** Who appeared in or left the followers between two syncs. */
struct ChangeEvent: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case gainedFollower
        case lostFollower
    }

    var id: UUID
    var kind: Kind
    var user: SocialUser
    var date: Date

    init(id: UUID = UUID(), kind: Kind, user: SocialUser, date: Date) {
        self.id = id
        self.kind = kind
        self.user = user
        self.date = date
    }
}

/** What a batch does to each person in it. */
enum BatchAction: String, Codable, Sendable {
    case unfollow
    case removeFollower

    var title: String {
        switch self {
        case .unfollow: return "Unfollow"
        case .removeFollower: return "Remove"
        }
    }

    var progressTitle: String {
        switch self {
        case .unfollow: return "Unfollowing"
        case .removeFollower: return "Removing followers"
        }
    }

    var pastTense: String {
        switch self {
        case .unfollow: return "Unfollowed"
        case .removeFollower: return "Removed"
        }
    }
}
