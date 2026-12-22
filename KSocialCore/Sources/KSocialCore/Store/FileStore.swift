import Foundation

/**
 * Everything KSocial keeps, as JSON files in Application Support: the
 * accounts, the last few snapshots of each, the follower changes, and the
 * day's action counts. Sessions are not here; they live in the keychain.
 */
final class FileStore: @unchecked Sendable {
    let root: URL
    /** Snapshots kept per account; changes between them are kept in the events log. */
    static let snapshotsKept = 4
    static let eventsKept = 2000

    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(root: URL) {
        self.root = root
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("KSocial", isDirectory: true)
    }

    // MARK: - Files

    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encoder.encode(value)
            #if os(Linux)
            try data.write(to: url, options: .atomic)
            #else
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #endif
        } catch {
            // A failed write leaves the previous file in place; the next save tries again.
        }
    }

    private var accountsDir: URL { root.appendingPathComponent("accounts", isDirectory: true) }

    /** Letters, digits, "-", "_" and "." stay; anything else is percent-encoded, so no two accounts share a folder. */
    private func accountDir(_ id: String) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let name = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
        return accountsDir.appendingPathComponent(name, isDirectory: true)
    }

    /**
     * Up to 1.3.0 every unusual character became "_", so "a.b" and "a_b" got
     * the same folder. Each account takes its own copy to its new folder.
     */
    func moveOldAccountFolders(_ ids: [String]) {
        var old: Set<URL> = []
        for id in ids {
            let name = String(id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
            let from = accountsDir.appendingPathComponent(name, isDirectory: true)
            let to = accountDir(id)
            guard from.lastPathComponent != to.lastPathComponent, !fm.fileExists(atPath: to.path), fm.fileExists(atPath: from.path) else { continue }
            do {
                try fm.copyItem(at: from, to: to)
                old.insert(from)
            } catch {
                try? fm.removeItem(at: to)
            }
        }
        // A folder that is some account's own under the new names stays.
        let current = Set(ids.map { accountDir($0).lastPathComponent })
        for url in old where !current.contains(url.lastPathComponent) { try? fm.removeItem(at: url) }
    }

    // MARK: - Accounts

    func loadAccounts() -> [Account] {
        read([Account].self, at: root.appendingPathComponent("accounts.json")) ?? []
    }

    func saveAccounts(_ accounts: [Account]) {
        write(accounts, to: root.appendingPathComponent("accounts.json"))
    }

    func deleteAccountData(_ id: String) {
        try? fm.removeItem(at: accountDir(id))
    }

    func deleteEverything() {
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: - Snapshots

    private func snapshotsDir(_ id: String) -> URL {
        accountDir(id).appendingPathComponent("snapshots", isDirectory: true)
    }

    private func snapshotFiles(_ id: String) -> [URL] {
        let files = (try? fm.contentsOfDirectory(at: snapshotsDir(id), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /** The newest snapshots, newest last. */
    func loadSnapshots(_ id: String, last count: Int = 2) -> [Snapshot] {
        snapshotFiles(id).suffix(count).compactMap { read(Snapshot.self, at: $0) }
    }

    /** Adds a snapshot and drops the oldest beyond what's kept. */
    func appendSnapshot(_ snapshot: Snapshot, for id: String) {
        let name = String(format: "%013.0f.json", snapshot.takenAt.timeIntervalSince1970 * 1000)
        write(snapshot, to: snapshotsDir(id).appendingPathComponent(name))
        let files = snapshotFiles(id)
        if files.count > Self.snapshotsKept {
            for url in files.prefix(files.count - Self.snapshotsKept) { try? fm.removeItem(at: url) }
        }
    }

    /** Rewrites the newest snapshot, after unfollowing or removing people from it. */
    func replaceLatestSnapshot(_ snapshot: Snapshot, for id: String) {
        if let latest = snapshotFiles(id).last {
            write(snapshot, to: latest)
        } else {
            appendSnapshot(snapshot, for: id)
        }
    }

    /** Rewrites the snapshot before the newest one, which new and lost followers are worked out against. */
    func replacePreviousSnapshot(_ snapshot: Snapshot, for id: String) {
        let files = snapshotFiles(id)
        guard files.count > 1 else { return }
        write(snapshot, to: files[files.count - 2])
    }

    // MARK: - Events

    func loadEvents(_ id: String) -> [ChangeEvent] {
        read([ChangeEvent].self, at: accountDir(id).appendingPathComponent("events.json")) ?? []
    }

    func saveEvents(_ events: [ChangeEvent], for id: String) {
        write(Array(events.prefix(Self.eventsKept)), to: accountDir(id).appendingPathComponent("events.json"))
    }

    // MARK: - Keep lists and the daily ledger

    func loadKeepList(_ id: String) -> Set<String> {
        Set(read([String].self, at: accountDir(id).appendingPathComponent("keep.json")) ?? [])
    }

    func saveKeepList(_ ids: Set<String>, for id: String) {
        write(ids.sorted(), to: accountDir(id).appendingPathComponent("keep.json"))
    }

    func loadLedger() -> DailyLedger {
        read(DailyLedger.self, at: root.appendingPathComponent("ledger.json")) ?? DailyLedger()
    }

    func saveLedger(_ ledger: DailyLedger) {
        write(ledger, to: root.appendingPathComponent("ledger.json"))
    }
}

/** Where sign-in cookies are kept: the keychain in the app, memory in tests. */
protocol SecretStore: AnyObject {
    func cookies(for accountID: String) -> [String: String]?
    func setCookies(_ cookies: [String: String], for accountID: String)
    func deleteCookies(for accountID: String)
    func deleteAll()
}

final class MemorySecretStore: SecretStore {
    private var values: [String: [String: String]] = [:]
    init() {}
    func cookies(for accountID: String) -> [String: String]? { values[accountID] }
    func setCookies(_ cookies: [String: String], for accountID: String) { values[accountID] = cookies }
    func deleteCookies(for accountID: String) { values.removeValue(forKey: accountID) }
    func deleteAll() { values = [:] }
}
