import SwiftUI
import UIKit

@main
struct KSocialApp: App {
    @State private var model: AppModel
    @State private var router = Router()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        WhatsNew.noteLaunch()
        // Requests and the sign-in page present themselves as Safari on this iPhone.
        KSocialHTTP.userAgent = KSocialHTTP.safariUserAgent(iOSVersion: UIDevice.current.systemVersion)
        #if DEBUG
        if DemoMode.isOn {
            _model = State(initialValue: DemoMode.makeModel())
            _router = State(initialValue: DemoMode.makeRouter())
            return
        }
        #endif
        _model = State(initialValue: AppModel(secrets: KeychainSecretStore(), makeClient: KSocialApp.makeClient))
    }

    /**
     * Instagram only answers requests that come from a browser, and takes
     * unfollows and removals only from its own pages, so its client works
     * through a hidden browser on instagram.com (WebTransport): requests
     * from inside it, actions on the site's pages. X answers direct requests.
     */
    nonisolated static func makeClient(_ platform: Platform, _ cookies: [String: String]) throws -> SocialClient {
        switch platform {
        case .instagram:
            let browser = WebTransport(platform: .instagram, cookies: cookies)
            return try InstagramClient(cookies: cookies, transport: browser, pages: browser)
        case .x:
            return try XClient(cookies: cookies)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(router)
        }
        .onChange(of: scenePhase) { _, phase in
            BackgroundTime.shared.update(phase: phase, busy: model.batch.isActive || model.syncs.values.contains { $0.isRunning })
        }
    }
}

/** Where the app's sheets are asked for, so any screen can open them. */
@MainActor
@Observable
final class Router {
    enum Tab: Hashable { case overview, followers, following, nonFollowers, settings }

    var tab: Tab = .overview
    /** A sign-in to show. */
    var login: Platform?
    var importing = false
    /** What's new: open on the first start after an update, or from Settings → About. */
    var whatsNew = false
}

/**
 * iOS gives an app that leaves the screen about half a minute before
 * pausing it. That's asked for while a sync or batch is running, so a quick
 * look at another app doesn't interrupt it.
 */
@MainActor
final class BackgroundTime {
    static let shared = BackgroundTime()
    private var task: UIBackgroundTaskIdentifier = .invalid

    func update(phase: ScenePhase, busy: Bool) {
        if phase == .background && busy {
            guard task == .invalid else { return }
            task = UIApplication.shared.beginBackgroundTask(withName: "KSocial work") {
                // Called on the main thread when the time is up.
                MainActor.assumeIsolated { BackgroundTime.shared.end() }
            }
        } else if phase == .active {
            end()
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/** The home-screen icon: the main one (cream, or charcoal in dark mode), or black for Midnight. */
enum AppIconSwitcher {
    static let midnightIcon = "AppIcon-Midnight"

    @MainActor
    static func apply(midnight: Bool) async -> String? {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return nil }
        let wanted: String? = midnight ? midnightIcon : nil
        guard app.alternateIconName != wanted else { return nil }
        do {
            try await app.setAlternateIconName(wanted)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
