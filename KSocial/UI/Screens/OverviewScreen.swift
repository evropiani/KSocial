import SwiftUI

/** The selected account at a glance: the numbers, the sync, the latest changes. */
struct OverviewScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.ks) private var c
    @State private var confirmHeld = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            if let account = model.selectedAccount {
                VStack(alignment: .leading, spacing: 16) {
                    header(account)
                    notices(account)
                    if let r = model.relationships[account.id] {
                        stats(r)
                        changes(account)
                    } else {
                        empty(account)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
        }
        .background(c.background.ignoresSafeArea())
        .navigationTitle("Overview")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { AccountMenu() }
        }
        .navigationDestination(for: ListKind.self) { kind in
            UserListScreen(kind: kind, showsAccountMenu: false)
        }
        .navigationDestination(for: ChangesRoute.self) { _ in
            ChangesScreen()
        }
        .refreshable {
            if let id = model.selectedAccount?.id, model.selectedAccount?.canAct == true { model.sync(id) }
        }
    }

    // MARK: - Header and sync

    private func header(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Avatar(url: account.avatarURL, name: account.username, size: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.displayName.isEmpty ? account.handle : account.displayName)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(account.handle).font(.subheadline).foregroundStyle(c.ink2).lineLimit(1)
                        PlatformBadge(platform: account.platform)
                    }
                    Text(syncedText(account))
                        .font(.caption)
                        .foregroundStyle(c.ink3)
                }
                Spacer(minLength: 0)
            }
            syncControl(account)
        }
        .ksCard(c)
    }

    private func syncedText(_ account: Account) -> String {
        guard let date = account.lastSyncedAt else { return "Not synced yet" }
        let source = model.snapshots[account.id]?.source == .imported ? "Imported" : "Synced"
        return "\(source) \(date.formatted(.relative(presentation: .named)))"
    }

    @ViewBuilder
    private func syncControl(_ account: Account) -> some View {
        switch model.syncs[account.id] ?? .idle {
        case .running(let progress):
            VStack(alignment: .leading, spacing: 8) {
                if let expected = progress.expected, expected > 0 {
                    ProgressView(value: min(1, Double(progress.loaded) / Double(expected)))
                        .tint(c.accent)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(c.accent)
                }
                HStack {
                    Text(progressText(progress))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(c.ink2)
                        .monospacedDigit()
                    Spacer()
                    Button("Cancel") { model.cancelSync(account.id) }
                        .font(.footnote.weight(.semibold))
                }
            }
        default:
            if account.canAct {
                Button {
                    Haptics.tap()
                    model.sync(account.id)
                } label: {
                    Label(account.lastSyncedAt == nil ? "Sync now" : "Sync again", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private func progressText(_ p: SyncProgress) -> String {
        switch p.phase {
        case .profile: return "Checking your profile…"
        case .followers, .following:
            let what = p.phase == .followers ? "followers" : "following"
            if let expected = p.expected { return "Loading \(what): \(p.loaded.formatted()) of \(expected.formatted())" }
            return "Loading \(what): \(p.loaded.formatted())"
        }
    }

    // MARK: - Notices

    @ViewBuilder
    private func notices(_ account: Account) -> some View {
        switch account.session {
        case .expired:
            Banner(systemImage: "exclamationmark.triangle.fill", title: "Signed out of \(account.platform.name)",
                   message: "The platform no longer accepts this sign-in. Your lists are still here; sign in again to sync and act on them.") {
                Button("Sign in again") { router.login = account.platform }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .none:
            Banner(systemImage: "tray.and.arrow.down.fill", title: "From a data download",
                   message: "You can look through and export these lists. To sync, unfollow or remove followers, sign in to \(account.platform.name).",
                   tone: .info) {
                Button("Sign in to \(account.platform.name)") { router.login = account.platform }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .active:
            EmptyView()
        }
        if let held = model.held[account.id] {
            Banner(systemImage: "exclamationmark.circle.fill", title: "The new lists look incomplete",
                   message: heldText(held, account)) {
                Button("Use these lists anyway") { confirmHeld = true }
                    .buttonStyle(SecondaryButtonStyle())
                    .confirmationDialog("Use the incomplete lists?", isPresented: $confirmHeld, titleVisibility: .visible) {
                        Button("Use them") { model.useHeldSync(account.id) }
                    } message: {
                        Text("People missing from them show as not following you, and as lost followers. Do this only if you think nobody is really missing.")
                    }
            }
        }
        if case .failed(let message) = model.syncs[account.id] ?? .idle {
            Banner(systemImage: "exclamationmark.circle.fill", title: "The last sync didn't finish", message: message)
        }
    }

    private func heldText(_ held: HeldSync, _ account: Account) -> String {
        let kept = model.snapshots[account.id] == nil
            ? "KSocial hasn't taken them over, because whoever is missing would look like they don't follow you."
            : "KSocial kept your last lists, because whoever is missing would look like they left."
        return "\(account.platform.name) sent \(held.summary). \(kept) Sync again in a while. If the numbers stay the same, the missing accounts are probably deactivated or hidden."
    }

    // MARK: - Numbers

    private func stats(_ r: Relationships) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: columns, spacing: 12) {
                card(.followers, r)
                card(.following, r)
            }
            NavigationLink(value: ListKind.notFollowingBack) {
                HStack(spacing: 14) {
                    Image(systemName: ListKind.notFollowingBack.systemImage)
                        .font(.title2.weight(.semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.count(.notFollowingBack).formatted())
                            .font(.title.weight(.bold))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("don't follow you back")
                            .font(.subheadline.weight(.medium))
                            .opacity(0.85)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.body.weight(.semibold)).opacity(0.7)
                }
                .foregroundStyle(c.onAccent)
                .padding(16)
                .background(c.accent, in: RoundedRectangle(cornerRadius: KRadius.card, style: .continuous))
            }
            .buttonStyle(.plain)
            LazyVGrid(columns: columns, spacing: 12) {
                card(.fans, r)
                card(.mutuals, r)
                card(.newFollowers, r)
                card(.lostFollowers, r)
            }
        }
    }

    private func card(_ kind: ListKind, _ r: Relationships) -> some View {
        NavigationLink(value: kind) {
            StatCard(kind: kind, value: r.count(kind))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Changes

    @ViewBuilder
    private func changes(_ account: Account) -> some View {
        let recent = Array((model.events[account.id] ?? []).prefix(8))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recent changes").font(.headline).foregroundStyle(c.ink)
                Spacer()
                if !(model.events[account.id] ?? []).isEmpty {
                    NavigationLink(value: ChangesRoute()) { Text("See all").font(.subheadline.weight(.semibold)) }
                }
            }
            if recent.isEmpty {
                Text("Followers who come and go show up here after your next syncs.")
                    .font(.footnote)
                    .foregroundStyle(c.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .ksCard(c, padding: 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(recent) { event in
                        ChangeRow(event: event, platform: account.platform)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        if event.id != recent.last?.id { Divider().overlay(c.line).padding(.leading, 70) }
                    }
                }
                .background(c.elevated, in: RoundedRectangle(cornerRadius: KRadius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: KRadius.card, style: .continuous).strokeBorder(c.line, lineWidth: 1))
            }
        }
        .padding(.top, 6)
    }

    private func empty(_ account: Account) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2.circle")
                .font(.system(size: 44))
                .foregroundStyle(c.accent)
            Text("Nothing loaded yet").font(.headline).foregroundStyle(c.ink)
            Text(account.canAct
                 ? "Sync to load your followers and the people you follow. Big accounts take a few minutes: KSocial reads the lists at a gentle pace."
                 : "Import a data download, or sign in, to load your lists.")
                .font(.footnote)
                .foregroundStyle(c.ink2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .ksCard(c, padding: 24)
    }
}

struct ChangesRoute: Hashable {}

/** "@jane followed you · 2 days ago" */
struct ChangeRow: View {
    @Environment(\.ks) private var c
    @Environment(\.openURL) private var openURL
    let event: ChangeEvent
    let platform: Platform

    var body: some View {
        Button {
            if let url = platform.profileURL(for: event.user) { openURL(url) }
        } label: {
            HStack(spacing: 12) {
                Avatar(url: event.user.avatarURL, name: event.user.username.isEmpty ? event.user.title : event.user.username, size: 42)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: event.kind == .gainedFollower ? "plus.circle.fill" : "minus.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(event.kind == .gainedFollower ? c.success : c.danger)
                            .background(Circle().fill(c.elevated))
                            .offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.user.username.isEmpty ? event.user.title : event.user.handle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                    Text(event.kind == .gainedFollower ? "followed you" : "unfollowed you")
                        .font(.footnote)
                        .foregroundStyle(c.ink2)
                }
                Spacer()
                Text(event.date.formatted(.relative(presentation: .named)))
                    .font(.caption)
                    .foregroundStyle(c.ink3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/** Every follower change KSocial has noticed, newest first. */
struct ChangesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.ks) private var c

    var body: some View {
        let account = model.selectedAccount
        let events = account.flatMap { model.events[$0.id] } ?? []
        List {
            ForEach(events) { event in
                ChangeRow(event: event, platform: account?.platform ?? .instagram)
                    .listRowBackground(c.background)
                    .listRowSeparatorTint(c.line)
            }
        }
        .listStyle(.plain)
        .ksPage(c)
        .navigationTitle("Changes")
        .overlay {
            if events.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "clock", description: Text("They appear after your next syncs."))
            }
        }
    }
}
