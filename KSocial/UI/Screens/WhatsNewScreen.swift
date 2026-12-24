import SwiftUI

struct WhatsNewItem: Identifiable {
    let icon: String
    let title: String
    let text: String
    var id: String { title }
}

/**
 * What each version brings, shown once on the first start after updating to
 * it. Add an entry with every update; a version without one shows its
 * release notes instead.
 */
@MainActor
enum WhatsNew {
    static let notes: [String: [WhatsNewItem]] = [
        "1.3.2": [
            WhatsNewItem(
                icon: "house.fill",
                title: "Announcements from one place",
                text: "KSocial's announcements come only from evropiani.com now. The old site, kultr.cc, is gone, so KSocial no longer asks it. Nothing else has changed."
            ),
        ],
        "1.3.1": [
            WhatsNewItem(
                icon: "checklist",
                title: "Incomplete lists are caught",
                text: "Now and then Instagram or X sends only part of a list. KSocial now compares it with your profile's numbers, keeps the last good one and tells you, so nobody looks lost who isn't."
            ),
            WhatsNewItem(
                icon: "pin.fill",
                title: "Kept people stay kept",
                text: "The keep list now also holds after importing a data download, and after signing in to an account you imported before."
            ),
            WhatsNewItem(
                icon: "checkmark.seal.fill",
                title: "Unfollows on X are checked",
                text: "Someone only counts as unfollowed or removed when X confirms it. People you remove yourself no longer show under Lost followers."
            ),
            WhatsNewItem(
                icon: "globe",
                title: "You see which site you're on",
                text: "The sign-in page shows its real address and warns you when a link leads away from Instagram or X."
            ),
        ],
        "1.3.0": [
            WhatsNewItem(
                icon: "sparkles",
                title: "What's new",
                text: "This page, once after every update. Settings → About → What's new opens it again."
            ),
            WhatsNewItem(
                icon: "house.fill",
                title: "A new home",
                text: "The K apps now live at evropiani.com. KSocial's announcements come from there, and the SideStore, AltStore and FlareStore source is evropiani.com/apps.json. The old link keeps working."
            ),
        ],
    ]

    static let version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    private static let seenKey = "ksocial.whatsNewSeen"
    /** The last version before this page came in: an update from it or older counts from here. */
    private static let firstWithPage = "1.2.0"

    /** Read once at launch, before anything this launch writes: whether KSocial ran on this phone before. */
    private static var ranBefore = false

    /** Call first thing at launch. */
    static func noteLaunch() {
        // Made on the very first launch, for the accounts and lists.
        ranBefore = FileManager.default.fileExists(atPath: FileStore.defaultRoot().path)
    }

    /** The version whose news this person has seen: as recorded; for an update from 1.2.0 or older, 1.2.0; nil when new. */
    static var seen: String? {
        if let seen = UserDefaults.standard.string(forKey: seenKey) { return seen }
        return ranBefore ? firstWithPage : nil
    }

    /** Whether to open the page: on the first start after an update. On a new install, notes this version as seen. */
    static func isDue() -> Bool {
        guard let seen else {
            markSeen()
            return false
        }
        guard Announcement.compare(seen, version) < 0 else { return false }
        if pages(since: seen).isEmpty {
            markSeen()
            return false
        }
        return true
    }

    static func markSeen() {
        UserDefaults.standard.set(version, forKey: seenKey)
    }

    static func items(for version: String) -> [WhatsNewItem] { notes[version] ?? [] }

    /**
     * Everything since [seen], newest first: this version's page, then each
     * release in between from its release notes. With [seen] unknown, this
     * version only.
     */
    static func pages(since seen: String?) -> [WhatsNewPage] {
        var out: [WhatsNewPage] = []
        let current = items(for: version)
        if !current.isEmpty {
            out.append(WhatsNewPage(version: version, items: current, notes: nil))
        } else if let entry = RELEASE_LOG.first(where: { $0.version == version }) {
            out.append(WhatsNewPage(version: version, items: [], notes: entry.notes))
        }
        guard let seen else { return out }
        for entry in RELEASE_LOG where entry.version != version
            && Announcement.compare(entry.version, seen) > 0
            && Announcement.compare(entry.version, version) <= 0 {
            out.append(WhatsNewPage(version: entry.version, items: [], notes: entry.notes))
        }
        return out
    }
}

/** One version on the What's new page. */
struct WhatsNewPage: Identifiable {
    let version: String
    /** The rows with icons, for a version that has them. */
    let items: [WhatsNewItem]
    /** Otherwise its release notes. */
    let notes: String?
    var id: String { version }
}

/**
 * The page itself: this version's changes, then those of every release since
 * the one you last saw, and one button.
 */
struct WhatsNewScreen: View {
    @Environment(\.ks) private var c
    let onDone: () -> Void

    var body: some View {
        let pages = WhatsNew.pages(since: WhatsNew.seen)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What's new in KSocial")
                        .font(.largeTitle.bold())
                        .foregroundStyle(c.ink)
                    Text(pages.count > 1 ? "Version \(WhatsNew.version), and everything since \(pages.last?.version ?? WhatsNew.version)" : "Version \(WhatsNew.version)")
                        .font(.subheadline)
                        .foregroundStyle(c.ink3)
                }
                .padding(.top, 32)
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                    if index > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            if index == 1 {
                                Text("Also new since you last updated")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(c.accent)
                            }
                            Text("KSocial \(page.version)")
                                .font(.title2.bold())
                                .foregroundStyle(c.ink)
                        }
                        .padding(.top, 8)
                    }
                    ForEach(page.items) { item in
                        HStack(alignment: .top, spacing: 16) {
                            Image(systemName: item.icon)
                                .font(.title2)
                                .foregroundStyle(c.accent)
                                .frame(width: 36)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.headline)
                                    .foregroundStyle(c.ink)
                                Text(item.text)
                                    .font(.subheadline)
                                    .foregroundStyle(c.ink2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let notes = page.notes {
                        ReleaseNotesText(markdown: notes)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Continue", action: onDone)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .background(c.background)
        }
        .background(c.background)
    }
}

/**
 * A release's notes from GitHub, drawn as text: headings, bullets (indented
 * ones too) and paragraphs, with bold and links. The install steps at the
 * end are left out: they're for GitHub, not for someone who already has it.
 */
private struct ReleaseNotesText: View {
    @Environment(\.ks) private var c
    let markdown: String

    enum Block {
        case heading(String)
        case bullet(Int, String)
        case paragraph(String)
    }

    static func blocks(_ markdown: String) -> [Block] {
        var out: [Block] = []
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if title.caseInsensitiveCompare("Install") == .orderedSame { break }
                out.append(.heading(title))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                let indent = raw.prefix { $0 == " " }.count
                out.append(.bullet(indent >= 2 ? 1 : 0, String(line.dropFirst(2))))
            } else {
                out.append(.paragraph(line))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(markdown).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text):
                    Text(inline(text))
                        .font(.headline)
                        .foregroundStyle(c.ink)
                        .padding(.top, 6)
                case .bullet(let level, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(level == 0 ? "•" : "◦").foregroundStyle(c.accent)
                        Text(inline(text)).foregroundStyle(c.ink2)
                    }
                    .font(.subheadline)
                    .padding(.leading, CGFloat(level) * 18)
                case .paragraph(let text):
                    Text(inline(text))
                        .font(.subheadline)
                        .foregroundStyle(c.ink2)
                }
            }
        }
        .tint(c.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
