import SwiftUI
import UIKit

/** A batch the user has asked for, waiting for their confirmation. */
private struct PendingBatch: Identifiable {
    let id = UUID()
    let action: BatchAction
    let users: [SocialUser]
}

/**
 * One list of people (followers, following, not following back…) with
 * search, sorting, selection, batch actions and export.
 */
struct UserListScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.ks) private var c
    @Environment(\.openURL) private var openURL
    let kind: ListKind
    var showsAccountMenu = false

    @State private var search = ""
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var pending: PendingBatch?
    @State private var shared: SharedFile?
    @State private var problem: String?
    /** Someone whose own followers and following are open. */
    @State private var person: SocialUser?

    var body: some View {
        Group {
            if let account = model.selectedAccount {
                content(account)
            } else {
                ContentUnavailableView("No account", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .navigationTitle(kind.title)
        .toolbar {
            if showsAccountMenu {
                ToolbarItem(placement: .topBarLeading) { AccountMenu() }
            }
        }
        .onChange(of: model.selectedAccountID) { _, _ in
            selecting = false
            selection = []
        }
    }

    @ViewBuilder
    private func content(_ account: Account) -> some View {
        let prefs = model.preferences
        let relationships = model.relationships[account.id]
        let all = relationships?.users(kind) ?? []
        let users = UserFilter.apply(all, search: search, sort: prefs.sort, hideVerified: prefs.hideVerified)
        let action = kind.batchAction

        List {
            Section {
                ForEach(users) { user in
                    row(user, account: account, relationships: relationships, action: action)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.explanation)
                        .font(.footnote)
                        .foregroundStyle(c.ink2)
                    Text(countText(shown: users.count, total: all.count))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(c.ink3)
                        .monospacedDigit()
                }
                .textCase(nil)
                .padding(.vertical, 4)
            }
        }
        .listStyle(.plain)
        .ksPage(c)
        .animation(.default, value: selecting)
        .searchable(text: $search, prompt: "Search names and usernames")
        .overlay {
            if relationships == nil {
                ContentUnavailableView("Not synced yet", systemImage: "arrow.triangle.2.circlepath",
                                       description: Text("Sync on the Overview tab to load this list."))
            } else if users.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("Nobody here", systemImage: kind.systemImage, description: Text(emptyText))
                } else {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !users.isEmpty {
                    Button(selecting ? "Done" : "Select") {
                        selecting.toggle()
                        selection = []
                    }
                    .fontWeight(selecting ? .semibold : .regular)
                }
                optionsMenu(users: users, account: account)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                selectionBar(users: users, account: account, action: action)
            }
        }
        .confirmationDialog(
            pending.map { "\($0.action.title) \($0.users.count == 1 ? $0.users[0].handle : "\($0.users.count) people")?" } ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { batch in
            Button("\(batch.action.title) \(min(batch.users.count, max(1, model.actionsLeftToday(account.id))).formatted())", role: .destructive) {
                start(batch, account: account)
            }
            Button("Cancel", role: .cancel) {}
        } message: { batch in
            Text(confirmationText(batch, account: account))
        }
        .sheet(item: $shared) { file in
            ActivityView(items: [file.url])
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .navigationDestination(item: $person) { someone in
            PersonScreen(user: someone, accountID: account.id)
        }
        #if DEBUG
        .onAppear {
            if DemoMode.isOn, DemoMode.screen == "person", person == nil { person = users.first }
        }
        #endif
        .alert("Can't do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ user: SocialUser, account: Account, relationships: Relationships?, action: BatchAction) -> some View {
        let kept = model.isKept(user, in: account.id)
        UserRow(
            user: user,
            tag: tag(for: user, relationships),
            kept: kept,
            selecting: selecting,
            selected: selection.contains(user.id)
        )
        .onTapGesture {
            if selecting {
                toggle(user)
            } else {
                person = user
            }
        }
        .listRowBackground(c.background)
        .listRowSeparatorTint(c.line)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if account.canAct {
                // Not role: .destructive, which would slide the row away before the confirmation.
                Button {
                    pending = PendingBatch(action: action, users: [user])
                } label: {
                    Label(action.title, systemImage: action == .unfollow ? "person.badge.minus" : "person.crop.circle.badge.xmark")
                }
                .tint(c.danger)
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                model.toggleKeep(user, in: account.id)
                selection.remove(user.id)
            } label: {
                Label(kept ? "Unkeep" : "Keep", systemImage: kept ? "pin.slash" : "pin")
            }
            .tint(c.accent)
        }
        .contextMenu {
            Button { person = user } label: { Label("Their followers & following", systemImage: "person.2") }
            if let url = account.platform.profileURL(for: user) {
                Button { openURL(url) } label: { Label("Open profile", systemImage: "safari") }
            }
            if !user.username.isEmpty {
                Button { UIPasteboard.general.string = user.username } label: { Label("Copy username", systemImage: "doc.on.doc") }
            }
            Button {
                model.toggleKeep(user, in: account.id)
                selection.remove(user.id)
            } label: {
                Label(kept ? "Remove from keep list" : "Keep (never batch)", systemImage: kept ? "pin.slash" : "pin")
            }
            if account.canAct {
                Divider()
                Button(role: .destructive) { pending = PendingBatch(action: action, users: [user]) } label: {
                    Label(action.title, systemImage: "person.badge.minus")
                }
            }
        }
    }

    private func tag(for user: SocialUser, _ r: Relationships?) -> String? {
        guard let r else { return nil }
        switch kind {
        case .followers, .newFollowers: return r.youFollow(user) ? "Mutual" : nil
        case .following: return r.followsYou(user) ? "Follows you" : nil
        case .lostFollowers: return r.youFollow(user) ? "You follow" : nil
        case .notFollowingBack, .fans, .mutuals: return nil
        }
    }

    private func toggle(_ user: SocialUser) {
        if selection.contains(user.id) { selection.remove(user.id) } else { selection.insert(user.id) }
    }

    private func countText(shown: Int, total: Int) -> String {
        let people = total == 1 ? "person" : "people"
        if shown == total { return "\(total.formatted()) \(people)" }
        return "\(shown.formatted()) of \(total.formatted()) \(people)"
    }

    private var emptyText: String {
        switch kind {
        case .notFollowingBack: return "Everyone you follow follows you back."
        case .fans: return "You follow back everyone who follows you."
        case .newFollowers, .lostFollowers: return "No changes between your last two syncs."
        default: return "This list is empty."
        }
    }

    // MARK: - Selection

    private func selectionBar(users: [SocialUser], account: Account, action: BatchAction) -> some View {
        let selectable = users.filter { !model.isKept($0, in: account.id) }
        let chosen = users.filter { selection.contains($0.id) }
        let allChosen = !selectable.isEmpty && selectable.allSatisfy { selection.contains($0.id) }
        return VStack(spacing: 10) {
            HStack {
                Button(allChosen ? "Deselect all" : "Select all") {
                    if allChosen {
                        selection = []
                    } else {
                        // People on the keep list are left out.
                        selection = Set(selectable.map(\.id))
                    }
                }
                .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(chosen.count.formatted()) selected")
                    .font(.subheadline)
                    .foregroundStyle(c.ink2)
                    .monospacedDigit()
            }
            Button {
                pending = PendingBatch(action: action, users: chosen)
            } label: {
                Text(chosen.isEmpty ? action.title : "\(action.title) \(chosen.count.formatted())")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(chosen.isEmpty || !account.canAct)
            if !account.canAct {
                Text("Sign in to \(account.platform.name) to act on this list.")
                    .font(.caption)
                    .foregroundStyle(c.ink3)
            } else {
                Text("\(model.actionsLeftToday(account.id).formatted()) of today's \(model.preferences.safety.policy.dailyLimit.formatted()) left")
                    .font(.caption)
                    .foregroundStyle(c.ink3)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider().overlay(c.line) }
    }

    private func confirmationText(_ batch: PendingBatch, account: Account) -> String {
        let preset = model.preferences.safety
        let left = model.actionsLeftToday(account.id)
        var parts: [String] = []
        if batch.action == .removeFollower {
            parts.append("They won't be notified, and they can follow you again.")
        }
        if batch.users.count > 1 {
            parts.append("KSocial goes through them one at a time at the \(preset.title) pace. \(preset.summary) Keep KSocial open while it works.")
        }
        if batch.users.count > left {
            parts.append("Only the first \(left.formatted()) fit in today's limit; do the rest tomorrow.")
        }
        return parts.joined(separator: "\n\n")
    }

    private func start(_ batch: PendingBatch, account: Account) {
        // The progress sheet opens once the confirmation has finished closing;
        // iOS won't present one while the other is still going away.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            do {
                try model.startBatch(batch.action, users: batch.users, accountID: account.id)
                selecting = false
                selection = []
            } catch {
                problem = error.localizedDescription
                Haptics.warning()
            }
        }
    }

    // MARK: - Options and export

    private func optionsMenu(users: [SocialUser], account: Account) -> some View {
        @Bindable var prefs = model.preferences
        let chosen = users.filter { selection.contains($0.id) }
        let exportable = selecting && !chosen.isEmpty ? chosen : users
        return Menu {
            Picker("Sort", selection: $prefs.sort) {
                ForEach(ListSort.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Hide verified accounts", isOn: $prefs.hideVerified)
            Divider()
            Menu {
                ForEach(ExportFormat.allCases) { format in
                    Button(format.title) { export(exportable, account: account, format: format) }
                }
            } label: {
                Label("Export \(exportable.count.formatted()) \(exportable.count == 1 ? "person" : "people")", systemImage: "square.and.arrow.up")
            }
            .disabled(exportable.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("Options")
        }
    }

    private func export(_ users: [SocialUser], account: Account, format: ExportFormat) {
        let name = Exporter.fileName(platform: account.platform, username: account.username, kind: kind, format: format)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try Exporter.data(users, platform: account.platform, format: format).write(to: url, options: .atomic)
            shared = SharedFile(url: url)
        } catch {
            problem = "The file couldn't be written: \(error.localizedDescription)"
        }
    }
}
