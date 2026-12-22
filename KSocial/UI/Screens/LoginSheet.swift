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
    /** The site the web page is really on, whatever was opened first. */
    @State private var host: String?

    var body: some View {
        NavigationStack {
            ZStack {
                WebLoginView(platform: platform, onHost: { host = $0 }) { cookies in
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
                Text(note)
                    .font(.caption)
                    .foregroundStyle(elsewhere ? c.danger : c.ink2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(c.background)
            }
            .alert("Couldn't sign in", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("Try again") {
                    host = nil
                    attempt += 1
                }
                Button("Cancel", role: .cancel) { dismiss() }
            } message: {
                Text(failure ?? "")
            }
        }
        .interactiveDismissDisabled(checking)
    }

    /** A link or a "Continue with…" button has led to someone else's site. */
    private var elsewhere: Bool { host.map { !platform.ownsCookieDomain($0) } ?? false }

    private var note: String {
        guard let host else { return "Opening \(platform.name)'s sign-in page…" }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard !elsewhere else {
            return "You're on \(site) now, which isn't \(platform.name)'s site. Only enter a password here if you know this site and meant to go there."
        }
        // Passkeys only work in apps the site has approved, so inside KSocial it has to be the password.
        return "You're on \(site). Your password goes only to \(platform.name). Passkeys can't be used inside apps: if \(platform.name) offers one, choose \"Try another way\" and use your password."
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
    /** Which site the page is on, each time that may have changed. */
    let onHost: (String?) -> Void
    let onSignedIn: ([String: String]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(platform: platform, onHost: onHost, onSignedIn: onSignedIn)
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
        let onHost: (String?) -> Void
        let onSignedIn: ([String: String]) -> Void
        private var delivered = false

        init(platform: Platform, onHost: @escaping (String?) -> Void, onSignedIn: @escaping ([String: String]) -> Void) {
            self.platform = platform
            self.onHost = onHost
            self.onSignedIn = onSignedIn
        }

        /** The new page has taken over from the one before, redirects included. */
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            onHost(webView.url?.host())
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
            var values = await read(store)
            guard !delivered, platform.requiredCookies.allSatisfy({ !(values[$0] ?? "").isEmpty }) else { return }
            delivered = true
            // The site sets and rotates a few more cookies right after signing in; let it finish.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let settled = await read(store)
            if platform.requiredCookies.allSatisfy({ !(settled[$0] ?? "").isEmpty }) { values = settled }
            onSignedIn(values)
        }

        private func read(_ store: WKHTTPCookieStore) async -> [String: String] {
            var values: [String: String] = [:]
            for cookie in await store.allCookies() where platform.ownsCookieDomain(cookie.domain) {
                values[cookie.name] = cookie.value
            }
            return values
        }
    }
}
