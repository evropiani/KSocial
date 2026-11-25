import Foundation

/** The signed-in user's own profile, as a platform reports it. */
struct Profile: Equatable, Sendable {
    var userID: String
    var username: String
    var displayName: String
    var avatarURL: URL?
    var followerCount: Int?
    var followingCount: Int?
}

/** How far a list download has got. */
struct SyncProgress: Equatable, Sendable {
    enum Phase: String, Sendable {
        case profile
        case followers
        case following
    }

    var phase: Phase
    var loaded: Int
    /** What the profile says, when known. */
    var expected: Int?
}

/** One signed-in account on one platform. */
protocol SocialClient: AnyObject, Sendable {
    var platform: Platform { get }
    /** The cookies as they stand now, to save after a run. */
    var cookies: [String: String] { get }

    func profile() async throws -> Profile
    func followers(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser]
    func following(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser]
    func unfollow(_ user: SocialUser) async throws
    func removeFollower(_ user: SocialUser) async throws
}

extension SocialClient {
    func perform(_ action: BatchAction, on user: SocialUser) async throws {
        switch action {
        case .unfollow: try await unfollow(user)
        case .removeFollower: try await removeFollower(user)
        }
    }
}

/** A random pause in a range; list pages are spaced like someone scrolling. */
func randomDelay(_ range: ClosedRange<Double>) -> TimeInterval {
    range.lowerBound >= range.upperBound ? range.lowerBound : Double.random(in: range)
}
