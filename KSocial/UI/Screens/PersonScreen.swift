import SwiftUI
import UIKit

/**
 * Someone else's followers and following: look through them, select some
 * (or all that are loaded) and export the usernames, one "@name" per line.
 * Tapping a person here opens their lists in turn.
 */
struct PersonScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.ks) private var c
    @Environment(\.openURL) private var openURL
    let user: SocialUser
    let accountID: String

    @State private var browser: PersonBrowser?
    @State private var setupProblem: String?
    @State private var side: ListSide = .followers
    @State private var search = ""
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var shared: SharedFile?
    @State private var problem: String?
    @State private var next: SocialUser?

    var body: some View {
        Group {
            if let browser {
                content(browser)
            } else if let setupProblem {
                ContentUnavailableView("Can't look through these lists", systemImage: "person.crop.circle.badge.exclamationmark",
                                       description: Text(setupProblem))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(c.background.ignoresSafeArea())
        .navigationTitle(user.username.isEmpty ? user.title : "@\(user.username)")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $next) { person in
            PersonScreen(user: person, accountID: accountID)
        }
        .task { setUp() }
        .onDisappear { browser?.stop() }
        .onChange(of: side) { _, newSide in
            selection = []
            browser?.start(newSide)
        }
    }

    private func setUp() {
        guard browser == nil, setupProblem == nil else { return }
        do {
            let made = try model.browser(for: user, accountID: accountID)
            browser = made
            made.start(side)
        } catch {
            setupProblem = error.localizedDescription
        }
    }

    // MARK: - Content

    @ViewBuilder
    private func content(_ browser: PersonBrowser) -> some View {
        let listing = browser.listing(side)
        let users = UserFilter.apply(listing.users, search: search, sort: .recent, hideVerified: false)
        let relationships = model.relationships[accountID]

        List {
            Section {
                header(browser)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                Picker("List", selection: $side) {
                    ForEach(ListSide.allCases) { Text(sideTitle($0, browser)).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Section {
                ForEach(users) { person in
                    UserRow(user: person, tag: tag(for: person, relationships), selecting: selecting,
                            selected: selection.contains(person.id))
                        .onTapGesture {
                            if selecting {
                                if selection.contains(person.id) { selection.remove(person.id) } else { selection.insert(person.id) }
                            } else {
                                next = person
                            }
                        }
                        .contextMenu {
                            if let url = browser.platform.profileURL(for: person) {
                                Button { openURL(url) } label: { Label("Open profile", systemImage: "safari") }
                            }
                            if !person.username.isEmpty {
                                Button { UIPasteboard.general.string = "@" + person.username } label: {
                                    Label("Copy @\(person.username)", systemImage: "doc.on.doc")
                                }
                            }
                        }
                        .listRowBackground(c.background)
                        .listRowSeparatorTint(c.line)
                }
                loadRow(browser, listing)
                    .listRowBackground(c.background)
                    .listRowSeparator(.hidden)
            } header: {
                Text(countText(browser, listing, shown: users.count))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(c.ink3)
                    .monospacedDigit()
                    .textCase(nil)
            }
        }
        .listStyle(.plain)
        .ksPage(c)
        .animation(.default, value: selecting)
        .searchable(text: $search, prompt: "Search loaded names")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !listing.users.isEmpty {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection = []
                    }
                    .fontWeight(selecting ? .semibold : .regular)
                }
                exportMenu(browser, users: users)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar(browser, users: users) }
        }
        .sheet(item: $shared) { file in
            ActivityView(items: [file.url])
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .alert("Can't export", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func header(_ browser: PersonBrowser) -> some View {
        let profile = browser.profile
        return HStack(spacing: 14) {
            Avatar(url: profile?.avatarURL ?? user.avatarURL, name: user.username.isEmpty ? user.title : user.username, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.map { $0.displayName.isEmpty ? user.title : $0.displayName } ?? user.title)
                    .font(.headline)
                    .foregroundStyle(c.ink)
                    .lineLimit(1)
                Text(user.handle)
                    .font(.subheadline)
                    .foregroundStyle(c.ink2)
                    .lineLimit(1)
                if let r = model.relationships[accountID] {
                    HStack(spacing: 6) {
                        if r.youFollow(user) { Tag(text: "You follow") }
                        if r.followsYou(user) { Tag(text: "Follows you") }
                    }
                }
            }
            Spacer(minLength: 0)
            if let url = browser.platform.profileURL(for: user) {
                Button {
                    openURL(url)
                } label: {
                    Image(systemName: "safari")
                        .font(.title3)
                        .foregroundStyle(c.accent)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Open profile")
            }
        }
        .padding(.vertical, 4)
    }

    private func sideTitle(_ side: ListSide, _ browser: PersonBrowser) -> String {
        guard let count = browser.expected(side) else { return side.title }
        return "\(side.title) · \(count.formatted(.number.notation(.compactName)))"
    }

    private func tag(for person: SocialUser, _ r: Relationships?) -> String? {
        guard let r else { return nil }
        if r.youFollow(person) && r.followsYou(person) { return "Mutual" }
        if r.youFollow(person) { return "You follow" }
        if r.followsYou(person) { return "Follows you" }
        return nil
    }

    private func countText(_ browser: PersonBrowser, _ listing: PersonBrowser.Listing, shown: Int) -> String {
        let loaded = listing.users.count
        var text: String
        if let expected = browser.expected(side), !listing.finished {
            text = "\(loaded.formatted()) of \(expected.formatted()) loaded"
        } else {
            text = "\(loaded.formatted()) \(loaded == 1 ? "person" : "people")"
        }
        if shown != loaded { text = "\(shown.formatted()) shown · " + text }
        return text
    }

    // MARK: - Loading

    @ViewBuilder
    private func loadRow(_ browser: PersonBrowser, _ listing: PersonBrowser.Listing) -> some View {
        if listing.loading {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading… \((listing.users.count + listing.loadingCount).formatted())")
                    .font(.subheadline)
                    .foregroundStyle(c.ink2)
                    .monospacedDigit()
                Spacer()
                Button("Stop") { browser.stop() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
            .padding(.vertical, 6)
        } else if let error = listing.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(c.danger)
                Button("Try again") { browser.load(side) }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
            .padding(.vertical, 6)
        } else if listing.started && !listing.finished {
            HStack(spacing: 12) {
                Button("Load \(PersonBrowser.stretch) more") { browser.load(side) }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Load all") { browser.load(side, all: true) }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.vertical, 6)
        } else if listing.finished {
            Text(listing.users.isEmpty ? "Nobody here." : "That's everyone.")
                .font(.footnote)
                .foregroundStyle(c.ink3)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
    }

    // MARK: - Selection and export

    private func selectionBar(_ browser: PersonBrowser, users: [SocialUser]) -> some View {
        let chosen = users.filter { selection.contains($0.id) }
        let allChosen = !users.isEmpty && users.allSatisfy { selection.contains($0.id) }
        return VStack(spacing: 10) {
            HStack {
                Button(allChosen ? "Deselect all" : "Select all") {
                    selection = allChosen ? [] : Set(users.map(\.id))
                }
                .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(chosen.count.formatted()) selected")
                    .font(.subheadline)
                    .foregroundStyle(c.ink2)
                    .monospacedDigit()
            }
            Button {
                export(chosen, browser, format: .txt)
            } label: {
                Label(chosen.isEmpty ? "Export usernames" : "Export \(chosen.count.formatted()) usernames",
                      systemImage: "square.and.arrow.up")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(chosen.isEmpty)
            Text("A text file with one @username per line.")
                .font(.caption)
                .foregroundStyle(c.ink3)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider().overlay(c.line) }
    }

    private func exportMenu(_ browser: PersonBrowser, users: [SocialUser]) -> some View {
        let chosen = users.filter { selection.contains($0.id) }
        let exportable = selecting && !chosen.isEmpty ? chosen : users
        return Menu {
            ForEach(ExportFormat.allCases) { format in
                Button(format.title) { export(exportable, browser, format: format) }
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .accessibilityLabel("Export")
        }
        .disabled(exportable.isEmpty)
    }

    private func export(_ users: [SocialUser], _ browser: PersonBrowser, format: ExportFormat) {
        guard !users.isEmpty else { return }
        let owner = user.username.isEmpty ? user.id : user.username
        let name = Exporter.fileName(platform: browser.platform, username: owner, side: side, format: format)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try Exporter.data(users, platform: browser.platform, format: format).write(to: url, options: .atomic)
            shared = SharedFile(url: url)
        } catch {
            problem = "The file couldn't be written: \(error.localizedDescription)"
        }
    }
}
