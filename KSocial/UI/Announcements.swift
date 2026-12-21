import SwiftUI
import UIKit

/**
 * One announcement from evropiani.com/announcements.json: news for the people
 * using the K apps (a new app, an update worth getting) that reaches apps
 * already installed, without an update. The format is described in
 * ANNOUNCEMENTS.md in the Kultr_Website repository; the same code is in
 * every K app.
 */
struct Announcement: Equatable, Identifiable {
    /** Never reused: once closed, an id stays closed on that device, even if its text changes. */
    let id: String
    let title: String
    let body: String
    /** Where the button goes; no button without one. */
    let link: URL?
    /** The button's label, "Open" without one. */
    let button: String?
    /** The apps it is for ("KTube", "Kultr" …); nil for every app. */
    let apps: [String]?
    /** "ios", "android", "web" or "desktop"; nil for all of them. */
    let platforms: [String]?
    /** Only from this version on. */
    let versionFrom: String?
    /** Only on versions lower than this. */
    let versionBelow: String?

    /** Whether it is meant for [app] on [platform] at [version]. */
    func fits(app: String, platform: String, version: String) -> Bool {
        func listed(_ names: [String]?, _ name: String) -> Bool {
            guard let names else { return true }
            return names.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard listed(apps, app), listed(platforms, platform) else { return false }
        if let versionFrom, Self.compare(version, versionFrom) < 0 { return false }
        if let versionBelow, Self.compare(version, versionBelow) >= 0 { return false }
        return true
    }

    /** -1, 0 or 1, comparing "1.5.2" with "1.6" number by number; a missing number counts as 0. */
    static func compare(_ a: String, _ b: String) -> Int {
        let x = numbers(a)
        let y = numbers(b)
        for i in 0..<max(x.count, y.count) {
            let left = i < x.count ? x[i] : 0
            let right = i < y.count ? y[i] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    /** "v1.6.0" → [1, 6, 0]. */
    private static func numbers(_ version: String) -> [Int] {
        version.split(separator: ".").map { part in
            let digits = part.drop { !($0.isASCII && $0.isNumber) }.prefix { $0.isASCII && $0.isNumber }
            return Int(String(digits)) ?? 0
        }
    }

    /**
     * The announcements in the file, in its order. One without an id or a
     * title is left out, and so is anything that isn't an object; nil when
     * the file isn't JSON at all.
     */
    static func parse(_ data: Data) -> [Announcement]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items = ((root as? [String: Any])?["announcements"] as? [Any]) ?? (root as? [Any]) ?? []
        return items.compactMap { item -> Announcement? in
            guard let fields = item as? [String: Any] else { return nil }
            func text(_ key: String) -> String? {
                let value: String?
                if let string = fields[key] as? String {
                    value = string
                } else if let number = fields[key] as? NSNumber {
                    value = number.stringValue
                } else {
                    value = nil
                }
                let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return trimmed.isEmpty ? nil : trimmed
            }
            // A list, or one name on its own; an empty list means everyone.
            func names(_ key: String) -> [String]? {
                if let one = text(key) { return [one] }
                let many = (fields[key] as? [Any] ?? [])
                    .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return many.isEmpty ? nil : many
            }
            guard let id = text("id"), let title = text("title") else { return nil }
            return Announcement(
                id: id,
                title: title,
                body: text("body") ?? "",
                link: text("link").flatMap(URL.init(string:)).flatMap { $0.scheme == nil ? nil : $0 },
                button: text("button"),
                apps: names("apps"),
                platforms: names("platforms"),
                versionFrom: text("versionFrom"),
                versionBelow: text("versionBelow")
            )
        }
    }
}

/**
 * Reads the announcements at launch and whenever the app comes back, at
 * most every ten minutes, and puts the first one for this app that hasn't
 * been closed on screen. Closing it, or following its link, keeps its id on
 * the device so it never shows again; the next one follows. Offline, or with
 * a broken file, nothing happens.
 */
@MainActor
final class Announcements: ObservableObject {
    /**
     * Where the file is read, in order: evropiani.com, and kultr.cc when that
     * can't answer. Both hold the same file with the same ids, so nothing
     * shows twice.
     */
    static let addresses = [
        URL(string: "https://evropiani.com/announcements.json")!,
        URL(string: "https://kultr.cc/announcements.json")!,
    ]
    private static let closedKey = "announcements.closed"

    /** The one on screen. */
    @Published private(set) var current: Announcement?
    private let app: String
    private var waiting: [Announcement] = []
    private var checkedAt: Date?
    private var checking = false

    init(app: String) {
        self.app = app
    }

    /** Debug builds (CI's simulator screenshots) leave the file alone. */
    private static var enabled: Bool {
        #if DEBUG
        return false
        #else
        return true
        #endif
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private var closed: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.closedKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.closedKey) }
    }

    func check() async {
        guard Self.enabled, !checking else { return }
        if let checkedAt, Date().timeIntervalSince(checkedAt) < 600 { return }
        checking = true
        defer { checking = false }
        guard let all = await Self.load() else { return }
        checkedAt = Date()
        let closed = Set(self.closed)
        let version = self.version
        waiting = all.filter { !closed.contains($0.id) && $0.fits(app: app, platform: "ios", version: version) }
        // The one on screen stays (with any new wording) while it is still in the file.
        let next = waiting.first { $0.id == current?.id } ?? waiting.first
        if next != current { current = next }
    }

    /**
     * The announcements from the first address that answers with a usable
     * file. One that can't be reached, answers with an error or sends
     * something that isn't JSON is passed over for the next; nil when none
     * works.
     */
    private static func load() async -> [Announcement]? {
        for address in addresses {
            let request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            guard let result = try? await URLSession.shared.data(for: request),
                  (result.1 as? HTTPURLResponse)?.statusCode == 200,
                  let all = Announcement.parse(result.0)
            else { continue }
            return all
        }
        return nil
    }

    func close() {
        guard let shown = current else { return }
        if !closed.contains(shown.id) { closed.append(shown.id) }
        waiting.removeAll { $0.id == shown.id }
        current = nil
        guard !waiting.isEmpty else { return }
        // The next one, once this one has faded out.
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            if current == nil { current = waiting.first }
        }
    }

    func open() {
        guard let link = current?.link else { return }
        close()
        UIApplication.shared.open(link)
    }
}

/** The card's colours, from the app's own theme. */
struct AnnouncementStyle {
    var card: Color
    var ink: Color
    var ink2: Color
    var accent: Color
    var onAccent: Color
    var radius: CGFloat = 24
}

extension View {
    /** Shows the announcements meant for [app] over this view. */
    func announcements(app: String, style: AnnouncementStyle) -> some View {
        modifier(AnnouncementLayer(app: app, style: style))
    }
}

private struct AnnouncementLayer: ViewModifier {
    let style: AnnouncementStyle
    @StateObject private var center: Announcements
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(app: String, style: AnnouncementStyle) {
        self.style = style
        _center = StateObject(wrappedValue: Announcements(app: app))
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    if let item = center.current {
                        Color.black.opacity(0.4)
                            .ignoresSafeArea()
                            .transition(.opacity)
                        AnnouncementCard(item: item, style: style, open: { center.open() }, close: { center.close() })
                            .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: center.current)
            }
            .task { await center.check() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await center.check() } }
            }
    }
}

/** Title, text and buttons on a raised card in the middle of the screen. */
private struct AnnouncementCard: View {
    let item: Announcement
    let style: AnnouncementStyle
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            // A long text scrolls inside the card instead of pushing the buttons away.
            ViewThatFits(in: .vertical) {
                words
                ScrollView { words }
            }
            VStack(spacing: 4) {
                if item.link != nil {
                    filled(item.button ?? "Open", action: open)
                    Button(action: close) {
                        Text("Close")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(style.ink2)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    filled("OK", action: close)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: 400)
        .background(style.card, in: RoundedRectangle(cornerRadius: style.radius, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 10)
        .padding(.horizontal, 24)
        .padding(.vertical, 48)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title)
                .font(.title3.bold())
                .foregroundStyle(style.ink)
            if !item.body.isEmpty {
                Text(item.body)
                    .font(.subheadline)
                    .foregroundStyle(style.ink2)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func filled(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.headline)
                .foregroundStyle(style.onAccent)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(style.accent, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
