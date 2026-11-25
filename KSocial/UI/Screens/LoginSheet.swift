import SwiftUI
import WebKit

/**
 * Signing in happens on the platform's own web page, inside KSocial. Once
 * the page has set its session cookies, KSocial keeps them (in the keychain)
 * and asks the platform who signed in. The password never passes through
 * KSocial's code.
 */
struct LoginSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.ks) private var c
    @Environment(\.dismiss) private var dismiss
    let platform: Platform

    @State private var checking = false
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ZStack {
                WebLoginView(platform: platform) { cookies in
                    Task { await finish(with: cookies) }
                }
                .id(attempt)
                .ignoresSafeArea(edges: .bottom)

                if checking {
                    VStack(spacing: 14) {
                        ProgressView().controlSize(.large).tint(c.accent)
                        Text("Checking your \(platform.name) account…")
                            .font(.headline)
                            .foregroundStyle(c.ink)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(c.background.opacity(0.94))
                }
            }
            .navigationTitle("Sign in to \(platform.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("You're on \(platform == .instagram ? "instagram.com" : "x.com"). Your password goes only to \(platform.name); KSocial keeps the sign-in on this iPhone.")
                    .font(.caption)
                    .foregroundStyle(c.ink2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(c.background)
            }
            .alert("Couldn't sign in", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("Try again") { attempt += 1 }
                Button("Cancel", role: .cancel) { dismiss() }
            } message: {
                Text(failure ?? "")
            }
        }
        .interactiveDismissDisabled(checking)
    }

    private func finish(with cookies: [String: String]) async {
        guard !checking else { return }
        checking = true
        do {
            let account = try await model.signIn(platform: platform, cookies: cookies)
            Haptics.success()
            router.tab = .overview
            dismiss()
            // The first sync starts right away, so the numbers are there when the sheet closes.
            if account.lastSyncedAt == nil || model.snapshots[account.id] == nil {
                model.sync(account.id)
            }
        } catch {
            checking = false
            failure = error.localizedDescription
        }
    }
}

/** The platform's sign-in page, watched for the session cookies. */
struct WebLoginView: UIViewRepresentable {
    let platform: Platform
    let onSignedIn: ([String: String]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(platform: platform, onSignedIn: onSignedIn)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // A fresh, private cookie jar for each sign-in, so several accounts never mix.
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.customUserAgent = KSocialHTTP.userAgent
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = context.coordinator
        config.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: platform.loginURL))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        web.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        let platform: Platform
        let onSignedIn: ([String: String]) -> Void
        private var delivered = false

        init(platform: Platform, onSignedIn: @escaping ([String: String]) -> Void) {
            self.platform = platform
            self.onSignedIn = onSignedIn
        }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in await self.check(cookieStore) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let store = webView.configuration.websiteDataStore.httpCookieStore
            Task { await check(store) }
        }

        private func check(_ store: WKHTTPCookieStore) async {
            guard !delivered else { return }
            let cookies = await store.allCookies()
            var values: [String: String] = [:]
            for cookie in cookies where platform.ownsCookieDomain(cookie.domain) {
                values[cookie.name] = cookie.value
            }
            guard !delivered, platform.requiredCookies.allSatisfy({ !(values[$0] ?? "").isEmpty }) else { return }
            delivered = true
            onSignedIn(values)
        }
    }
}
