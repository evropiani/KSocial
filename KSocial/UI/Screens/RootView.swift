import SwiftUI
import UIKit

/** Applies the theme and decides between the welcome and the app itself. */
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        @Bindable var router = router
        let prefs = model.preferences
        let dark = prefs.appearance == .system ? systemScheme == .dark : prefs.appearance == .dark
        let colors = KColors.make(dark: dark, midnight: prefs.midnight && dark)

        Group {
            if model.accounts.isEmpty {
                WelcomeScreen()
            } else {
                MainTabs()
            }
        }
        .announcements(app: "KSocial", style: AnnouncementStyle(
            card: colors.elevated, ink: colors.ink, ink2: colors.ink2,
            accent: colors.accent, onAccent: colors.onAccent, radius: KRadius.card
        ))
        .environment(\.ks, colors)
        .tint(colors.accent)
        .background(colors.background.ignoresSafeArea())
        .preferredColorScheme(prefs.appearance == .system ? nil : (dark ? .dark : .light))
        .sheet(item: $router.login) { platform in
            LoginSheet(platform: platform)
                .environment(\.ks, colors)
                .tint(colors.accent)
        }
        .onAppear {
            if WhatsNew.isDue() { router.whatsNew = true }
        }
        .sheet(isPresented: $router.whatsNew, onDismiss: { WhatsNew.markSeen() }) {
            WhatsNewScreen { router.whatsNew = false }
                .environment(\.ks, colors)
                .tint(colors.accent)
        }
        .sheet(isPresented: $router.importing) {
            ImportSheet()
                .environment(\.ks, colors)
                .tint(colors.accent)
        }
        .sheet(isPresented: Binding(
            get: { model.batch.job != nil },
            set: { shown in if !shown { model.batch.dismiss() } }
        )) {
            BatchSheet()
                .environment(\.ks, colors)
                .tint(colors.accent)
        }
        .onChange(of: model.batch.isActive) { _, active in
            // The screen stays on while a batch works through its list.
            UIApplication.shared.isIdleTimerDisabled = active
        }
        #if DEBUG
        .task {
            if DemoMode.isOn { DemoMode.afterLaunch(model) }
        }
        #endif
    }
}

struct MainTabs: View {
    @Environment(Router.self) private var router
    @Environment(\.ks) private var c

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            NavigationStack { OverviewScreen() }
                .tabItem { Label("Overview", systemImage: "square.grid.2x2") }
                .tag(Router.Tab.overview)
            NavigationStack { UserListScreen(kind: .followers, showsAccountMenu: true) }
                .tabItem { Label("Followers", systemImage: "person.2") }
                .tag(Router.Tab.followers)
            NavigationStack { UserListScreen(kind: .following, showsAccountMenu: true) }
                .tabItem { Label("Following", systemImage: "person.badge.plus") }
                .tag(Router.Tab.following)
            NavigationStack { UserListScreen(kind: .notFollowingBack, showsAccountMenu: true) }
                .tabItem { Label("Not Back", systemImage: "person.crop.circle.badge.xmark") }
                .tag(Router.Tab.nonFollowers)
            NavigationStack { SettingsScreen() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Router.Tab.settings)
        }
    }
}

/** The account picker at the top of a screen, with adding and importing. */
struct AccountMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.ks) private var c

    var body: some View {
        Menu {
            Picker("Account", selection: Binding(
                get: { model.selectedAccount?.id ?? "" },
                set: { model.selectedAccountID = $0 }
            )) {
                ForEach(model.accounts) { account in
                    Text("\(account.handle) · \(account.platform.name)").tag(account.id)
                }
            }
            Divider()
            Button { router.login = .instagram } label: { Label("Add Instagram account", systemImage: "plus") }
            Button { router.login = .x } label: { Label("Add X account", systemImage: "plus") }
            Button { router.importing = true } label: { Label("Import data download…", systemImage: "square.and.arrow.down") }
        } label: {
            HStack(spacing: 6) {
                if let account = model.selectedAccount {
                    Avatar(url: account.avatarURL, name: account.username, size: 26)
                    Text(account.handle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(c.ink)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(c.ink3)
            }
        }
        .accessibilityLabel("Account: \(model.selectedAccount?.handle ?? "none")")
    }
}
