import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.ks) private var c

    @State private var removing: Account?
    @State private var confirmWipe = false
    @State private var iconProblem: String?

    var body: some View {
        @Bindable var prefs = model.preferences
        Form {
            accounts
            appearance(prefs: prefs)
            safety(prefs: prefs)
            Section("Lists") {
                Toggle("Hide verified accounts", isOn: $prefs.hideVerified)
                    .tint(c.accent)
                Picker("Order", selection: $prefs.sort) {
                    ForEach(ListSort.allCases) { Text($0.title).tag($0) }
                }
            }
            .listRowBackground(c.elevated)
            about
        }
        .ksPage(c)
        .navigationTitle("Settings")
        .confirmationDialog(
            "Remove \(removing?.handle ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { account in
            Button("Remove from KSocial", role: .destructive) { model.remove(account.id) }
        } message: { account in
            Text(account.session == .none
                 ? "KSocial forgets the lists and the changes. Nothing changes on the account itself."
                 : "KSocial forgets the sign-in, the lists and the changes. \(account.platform.name) isn't told, so the sign-in stays open on its side: to end it there too, log this device out in \(account.platform.name)'s security settings.")
        }
        .confirmationDialog("Delete all KSocial data?", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) { model.deleteEverything() }
        } message: {
            Text("Every account, sign-in, list and change is removed from this iPhone. Instagram and X aren't told: to end the sign-ins there too, log this device out in their security settings.")
        }
        .alert("Couldn't change the icon", isPresented: Binding(get: { iconProblem != nil }, set: { if !$0 { iconProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(iconProblem ?? "")
        }
    }

    // MARK: - Accounts

    private var accounts: some View {
        Section {
            ForEach(model.accounts) { account in
                HStack(spacing: 12) {
                    Avatar(url: account.avatarURL, name: account.username, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(account.handle).font(.body.weight(.medium)).foregroundStyle(c.ink).lineLimit(1)
                            PlatformBadge(platform: account.platform)
                        }
                        Text(status(account))
                            .font(.caption)
                            .foregroundStyle(account.session == .expired ? c.danger : c.ink3)
                    }
                    Spacer()
                    if account.session != .active {
                        Button("Sign in") { router.login = account.platform }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                }
                .swipeActions {
                    Button("Remove") { removing = account }
                        .tint(c.danger)
                }
                .contextMenu {
                    Button(role: .destructive) { removing = account } label: { Label("Remove from KSocial", systemImage: "trash") }
                }
            }
            Menu {
                Button("Instagram") { router.login = .instagram }
                Button("X") { router.login = .x }
            } label: {
                Label("Add account", systemImage: "plus.circle")
            }
            Button {
                router.importing = true
            } label: {
                Label("Import data download…", systemImage: "square.and.arrow.down")
            }
        } header: {
            Text("Accounts")
        } footer: {
            Text("Swipe an account to remove it from KSocial.")
        }
        .listRowBackground(c.elevated)
    }

    private func status(_ account: Account) -> String {
        switch account.session {
        case .active: return "Signed in"
        case .expired: return "Signed out: sign in again to sync"
        case .none: return "From a data download"
        }
    }

    // MARK: - Appearance

    private func appearance(prefs: Preferences) -> some View {
        @Bindable var prefs = prefs
        return Group {
            Section {
                Picker("Theme", selection: $prefs.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } header: {
                Text("Appearance")
            }
            Section {
                Toggle(isOn: $prefs.midnight) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Midnight mode")
                        Text("Pure black instead of charcoal, for OLED screens, and a black app icon.")
                            .font(.footnote)
                            .foregroundStyle(c.ink3)
                    }
                }
                .tint(c.accent)
                .onChange(of: prefs.midnight) { _, on in
                    Task {
                        if let problem = await AppIconSwitcher.apply(midnight: on) { iconProblem = problem }
                    }
                }
                HStack(spacing: 18) {
                    iconPreview("Light", colors: .make(dark: false, midnight: false))
                    iconPreview("Dark", colors: .make(dark: true, midnight: false))
                    iconPreview("Midnight", colors: .make(dark: true, midnight: true))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            } footer: {
                Text("With Midnight off, the app icon follows your iPhone: cream normally, charcoal when the Home Screen is dark. With Midnight on, it's black.")
            }
            .listRowBackground(c.elevated)
        }
    }

    private func iconPreview(_ label: String, colors: KColors) -> some View {
        let current = label == "Midnight" ? model.preferences.midnight : (!model.preferences.midnight && (label == "Dark") == c.dark)
        return VStack(spacing: 6) {
            LogoMark(size: 56)
                .environment(\.ks, colors)
                .overlay {
                    RoundedRectangle(cornerRadius: 56 * 0.225, style: .continuous)
                        .strokeBorder(current ? c.accent : .clear, lineWidth: 2.5)
                        .padding(-4)
                }
            Text(label).font(.caption).foregroundStyle(current ? c.ink : c.ink3)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    // MARK: - Safety

    private func safety(prefs: Preferences) -> some View {
        @Bindable var prefs = prefs
        return Section {
            Picker("Pace", selection: $prefs.safety) {
                ForEach(SafetyPreset.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(prefs.safety.summary)
                .font(.footnote)
                .foregroundStyle(c.ink2)
            if let account = model.selectedAccount, account.canAct {
                LabeledContent("Used today by \(account.handle)") {
                    Text("\(model.actionsToday(account.id).formatted()) of \(prefs.safety.policy.dailyLimit.formatted())")
                        .monospacedDigit()
                }
                .font(.subheadline)
            }
        } header: {
            Text("Safety")
        } footer: {
            Text("Instagram and X restrict accounts that unfollow too many people too fast, sometimes for days. A batch stops by itself at the first sign of that.")
        }
        .listRowBackground(c.elevated)
    }

    // MARK: - About

    private var about: some View {
        Section {
            NavigationLink("How KSocial works") { AboutScreen() }
            NavigationLink("Request log") { RequestLogScreen() }
            Button("What's new") { router.whatsNew = true }
            LabeledContent("Version", value: Bundle.main.versionString)
            Button("Delete all data", role: .destructive) { confirmWipe = true }
                .foregroundStyle(c.danger)
        } header: {
            Text("About")
        }
        .listRowBackground(c.elevated)
    }
}

extension Bundle {
    var versionString: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }
}

struct AboutScreen: View {
    @Environment(\.ks) private var c

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Spacer()
                    LogoMark(size: 80)
                    Spacer()
                }
                .padding(.top, 8)
                section("On your iPhone only",
                        "You sign in on Instagram's or X's own page inside KSocial. KSocial keeps that sign-in in the keychain and your lists in its own storage on this iPhone. There's no KSocial server and no account, and your lists and sign-ins go nowhere but to Instagram and X.\n\nWhen it opens, KSocial also loads its announcements from evropiani.com, or from kultr.cc if that can't be reached. Nothing about you or your accounts is sent; like any website, they see your IP address.")
                section("How the lists are read",
                        "Neither platform offers an official way for apps to read your follower lists or to unfollow on your behalf. KSocial uses the same requests their websites make in Safari, with your sign-in, at a gentle pace. This is against their terms of use, as is every follower app of this kind, so use it with that in mind.")
                section("Staying safe",
                        "Batches go one person at a time, wait a random while between people, rest after every few and stop at a daily limit (Settings → Safety). They stop on their own at the first rate limit or block. If a platform asks you to confirm it's you, do that in its app, then sign in to KSocial again.")
                section("Without signing in",
                        "Instagram's \"Download your information\" and X's archive contain your followers and following. Import those to see who doesn't follow back and to export lists, with no sign-in at all.")
                section("New and lost followers",
                        "Each sync is compared with the one before it. Who appeared is a new follower, who's gone unfollowed you (or deactivated). When a list comes back clearly shorter than your profile says, KSocial keeps the last one and tells you. The changes are kept under Recent changes.")
            }
            .padding(20)
        }
        .background(c.background.ignoresSafeArea())
        .navigationTitle("How KSocial works")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).foregroundStyle(c.ink)
            Text(text).font(.subheadline).foregroundStyle(c.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}
