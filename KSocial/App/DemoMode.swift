#if DEBUG
import Foundation

/**
 * Made-up accounts for the screenshots CI takes in the simulator. Debug
 * builds only, and only when launched with KSOCIAL_DEMO=1; KSOCIAL_SCREEN
 * picks the screen and KSOCIAL_LOOK the theme (light, dark, midnight).
 */
@MainActor
enum DemoMode {
    private static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var isOn: Bool { env["KSOCIAL_DEMO"] == "1" }
    static var screen: String { env["KSOCIAL_SCREEN"] ?? "overview" }

    static func makeModel() -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ksocial-demo-\(UUID().uuidString)")
        let suite = "ksocial-demo"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let prefs = Preferences(defaults: defaults)
        let look = env["KSOCIAL_LOOK"] ?? "dark"
        prefs.appearance = look == "light" ? .light : .dark
        prefs.midnight = look == "midnight"
        let store = FileStore(root: root)
        let secrets = MemorySecretStore()
        if screen != "welcome" { seed(store: store, secrets: secrets, defaults: defaults) }
        let client = DemoClient()
        return AppModel(store: store, secrets: secrets, defaults: defaults, preferences: prefs, makeClient: { _, _ in client })
    }

    static func makeRouter() -> Router {
        let router = Router()
        switch screen {
        case "followers": router.tab = .followers
        case "following", "person": router.tab = .following
        case "notback", "batch": router.tab = .nonFollowers
        case "settings": router.tab = .settings
        case "whatsnew": router.whatsNew = true
        default: router.tab = .overview
        }
        return router
    }

    /** Things that happen after the screen is up. */
    static func afterLaunch(_ model: AppModel) {
        if screen == "webtest" {
            Task { await webTest() }
            return
        }
        if screen == "incomplete", let account = model.selectedAccount {
            model.sync(account.id)
            return
        }
        guard screen == "batch", let account = model.selectedAccount,
              let users = model.relationships[account.id]?.notFollowingBack else { return }
        try? model.startBatch(.unfollow, users: Array(users.prefix(12)), accountID: account.id)
    }

    /**
     * Sends one real request to Instagram through the hidden web view, signed
     * out, and writes what came back to Documents/webtest.txt for CI to read:
     * proof the web view loads, fetch() runs and the reply comes back whole.
     */
    static func webTest() async {
        let transport = WebTransport(platform: .instagram, cookies: [:])
        var request = URLRequest(url: URL(string: "https://www.instagram.com/api/v1/users/web_profile_info/?username=instagram")!)
        request.setValue(InstagramClient.appID, forHTTPHeaderField: "X-IG-App-ID")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("dropped=yes", forHTTPHeaderField: "Cookie")
        var lines: [String] = []
        let started = Date()
        do {
            let (data, response) = try await transport.send(request)
            lines.append("status \(response.statusCode)")
            lines.append("url \(response.url?.absoluteString ?? "-")")
            lines.append("content-type \(response.value(forHTTPHeaderField: "Content-Type") ?? "-")")
            lines.append("bytes \(data.count)")
            lines.append("body \(String(decoding: data.prefix(240), as: UTF8.self))")
            let cookies = await transport.liveCookies() ?? [:]
            lines.append("cookies \(cookies.keys.sorted().joined(separator: ","))")
        } catch {
            lines.append("error \(error)")
        }
        // A real profile page and the unfollow script, signed out: it can only
        // look (there's no Following button to tap), which is the point.
        do {
            let page = try await transport.run(InstagramPageScripts.unfollow, at: InstagramClient.pageURL("instagram/"),
                                               arguments: ["username": "instagram"])
            lines.append("page state \(page["state"].text ?? "-")")
            lines.append("page path \(page["path"].text ?? "-")")
            lines.append("page detail \(page["detail"].string ?? "")")
            lines.append("page requests \(page["requests"].array.count)")
        } catch {
            lines.append("page error \(error)")
        }
        lines.append(String(format: "seconds %.1f", Date().timeIntervalSince(started)))
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("webtest.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    nonisolated static let names = [
        "Maya Lindqvist", "Jonas Berg", "Amira Haddad", "Leo Moreau", "Sofia Rossi", "Noah Fischer", "Lena Novak",
        "Omar Khalil", "Elif Yilmaz", "Lucas Silva", "Hana Sato", "Felix Wagner", "Ines Duarte", "Arjun Mehta",
        "Clara Jensen", "Mateo Garcia", "Zoe Laurent", "Ravi Patel", "Mila Petrova", "Theo Martin", "Nora Eriksen",
        "Samir Aziz", "Julia Kowalski", "Hugo Bernard", "Aiko Tanaka", "Diego Torres", "Freya Olsen", "Karim Nasser",
        "Lea Hofmann", "Mateus Costa", "Selin Demir", "Oscar Nilsson", "Yara Mansour", "Emil Andersen", "Valentina Cruz",
        "Ben Carter", "Ida Holm", "Tariq Saleh", "Chloe Dubois", "Anton Weber", "Layla Rahman", "Max Keller",
        "Studio Ferro", "Daily Brew Café", "Nordic Design Co", "Atlas Running Club",
    ]

    nonisolated static func users(_ range: Range<Int>) -> [SocialUser] {
        range.map { i in
            let name = names[i % names.count]
            let handle = name.lowercased().replacingOccurrences(of: " ", with: ".").replacingOccurrences(of: "é", with: "e")
            return SocialUser(id: "\(1000 + i)", username: handle, displayName: name,
                              isVerified: i % 11 == 3, isPrivate: i % 7 == 2)
        }
    }

    private static func seed(store: FileStore, secrets: SecretStore, defaults: UserDefaults) {
        let now = Date()
        let account = Account(platform: .instagram, userID: "42", username: "senna.studio", displayName: "Senna Studio",
                              avatarURL: nil, followerCount: 38, followingCount: 34, addedAt: now.addingTimeInterval(-86_400 * 30),
                              lastSyncedAt: now.addingTimeInterval(-60 * 14), session: .active)
        let second = Account(platform: .x, userID: "77", username: "senna", displayName: "Senna",
                             avatarURL: nil, followerCount: nil, followingCount: nil, addedAt: now,
                             lastSyncedAt: nil, session: .active)
        store.saveAccounts([account, second])
        secrets.setCookies(["sessionid": "demo", "ds_user_id": "42", "csrftoken": "demo"], for: account.id)
        secrets.setCookies(["auth_token": "demo", "ct0": "demo", "twid": "u%3D77"], for: second.id)
        let followersBefore = users(0..<36)
        let followersNow = Array(users(0..<36).dropFirst(2)) + users(36..<40)
        let following = users(4..<24) + users(40..<46) + users(30..<38)
        store.appendSnapshot(Snapshot(takenAt: now.addingTimeInterval(-86_400 * 2), source: .live, followers: followersBefore, following: following), for: account.id)
        store.appendSnapshot(Snapshot(takenAt: now.addingTimeInterval(-60 * 14), source: .live, followers: followersNow, following: following), for: account.id)
        let events = users(36..<40).enumerated().map { ChangeEvent(kind: .gainedFollower, user: $1, date: now.addingTimeInterval(-60 * 14 - Double($0) * 3600)) }
            + users(0..<2).map { ChangeEvent(kind: .lostFollower, user: $0, date: now.addingTimeInterval(-60 * 14)) }
        store.saveEvents(events, for: account.id)
        defaults.set(account.id, forKey: "selectedAccount")
    }
}

/** Pretends to be a platform: answers at once, acts after a moment. */
final class DemoClient: SocialClient, @unchecked Sendable {
    let platform = Platform.instagram
    var cookies: [String: String] { ["sessionid": "demo", "ds_user_id": "42", "csrftoken": "demo"] }

    func profile() async throws -> Profile {
        Profile(userID: "42", username: "senna.studio", displayName: "Senna Studio", followerCount: 38, followingCount: 34)
    }

    func followers(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        // For the notice about lists that came back short.
        if ProcessInfo.processInfo.environment["KSOCIAL_SCREEN"] == "incomplete" { return DemoMode.users(2..<14) }
        return DemoMode.users(2..<40)
    }

    func following(expected: Int?, progress: @escaping @Sendable (SyncProgress) -> Void) async throws -> [SocialUser] {
        DemoMode.users(4..<24) + DemoMode.users(40..<46) + DemoMode.users(30..<38)
    }

    func unfollow(_ user: SocialUser) async throws {
        try await Task.sleep(nanoseconds: 400_000_000)
    }

    func removeFollower(_ user: SocialUser) async throws {
        try await Task.sleep(nanoseconds: 400_000_000)
    }

    func lookup(_ user: SocialUser) async throws -> Profile {
        Profile(userID: user.id, username: user.username, displayName: user.displayName, followerCount: 1284, followingCount: 312)
    }

    /** Everyone's lists are the made-up names, shuffled by whose they are. */
    func list(_ side: ListSide, of userID: String, after cursor: String?, upTo limit: Int,
              progress: @escaping @Sendable (Int) -> Void) async throws -> ListChunk {
        let seed = (Int(userID) ?? 0) + (side == .followers ? 0 : 7)
        let everyone = DemoMode.users(0..<46).enumerated()
            .sorted { ($0.offset * 31 + seed) % 46 < ($1.offset * 31 + seed) % 46 }
            .map(\.element)
        let start = Int(cursor ?? "0") ?? 0
        let end = min(start + 24, everyone.count)
        try await Task.sleep(nanoseconds: 300_000_000)
        progress(end - start)
        return ListChunk(users: Array(everyone[start..<end]), next: end < everyone.count ? String(end) : nil)
    }
}
#endif
