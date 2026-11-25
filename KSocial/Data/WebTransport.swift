import Foundation
import UIKit
import WebKit

/** A request for the web view to send, in plain values that can cross to the main actor. */
struct WebRequest: Sendable {
    var url: String
    var method: String
    var headers: [String: String]
    var body: String?

    /** Headers a page can't set itself: the browser supplies its own. */
    static let browserHeaders: Set<String> = [
        "cookie", "user-agent", "origin", "referer", "host", "content-length", "accept-encoding", "connection",
    ]

    init(_ request: URLRequest) {
        url = request.url?.absoluteString ?? ""
        method = request.httpMethod ?? "GET"
        headers = (request.allHTTPHeaderFields ?? [:]).filter { !Self.browserHeaders.contains($0.key.lowercased()) }
        body = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
    }
}

struct WebResponse: Sendable {
    var url: String
    var status: Int
    var headers: [String: String]
    var body: Data
}

/**
 * Sends requests from inside a hidden web view on the platform's own site,
 * with fetch(). To the platform they are Safari's own requests: its cookies
 * (the session ones included, which a page's script can't even read), its
 * headers, its connection. Instagram turns away anything less.
 */
final class WebTransport: HTTPTransport, @unchecked Sendable {
    private let box: WebSessionBox

    init(platform: Platform, cookies: [String: String]) {
        box = WebSessionBox(platform: platform, cookies: cookies)
    }

    deinit {
        let box = self.box
        Task { @MainActor in box.close() }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let response = try await box.fetch(WebRequest(request))
        guard let url = URL(string: response.url) ?? request.url,
              let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/2", headerFields: response.headers)
        else { throw SocialError.network("No response") }
        return (response.body, http)
    }

    func liveCookies() async -> [String: String]? {
        await box.cookies()
    }
}

/** Holds the web view for a transport; made on first use, on the main actor. */
final class WebSessionBox: @unchecked Sendable {
    let platform: Platform
    let cookies: [String: String]
    @MainActor private var session: WebSession?

    init(platform: Platform, cookies: [String: String]) {
        self.platform = platform
        self.cookies = cookies
    }

    @MainActor
    private func current() -> WebSession {
        if let session { return session }
        let made = WebSession(platform: platform, cookies: cookies)
        session = made
        return made
    }

    @MainActor
    func fetch(_ request: WebRequest) async throws -> WebResponse {
        try await current().fetch(request)
    }

    @MainActor
    func cookies() async -> [String: String]? {
        guard let session else { return nil }
        return await session.cookies()
    }

    @MainActor
    func close() {
        session?.close()
        session = nil
    }
}

/** The hidden web view itself. */
@MainActor
final class WebSession: NSObject, WKNavigationDelegate {
    let platform: Platform
    private let initialCookies: [String: String]
    private let web: WKWebView
    private var ready = false
    private var navigation: CheckedContinuation<Void, Error>?

    init(platform: Platform, cookies: [String: String]) {
        self.platform = platform
        self.initialCookies = cookies
        let config = WKWebViewConfiguration()
        // Its own private cookie jar, filled from the keychain: accounts never mix.
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        web.customUserAgent = KSocialHTTP.userAgent
        web.isUserInteractionEnabled = false
        web.alpha = 0.01
        web.accessibilityElementsHidden = true
        super.init()
        web.navigationDelegate = self
    }

    /** A small page on the site, so the requests are the site's own (same origin). */
    private var page: URL {
        switch platform {
        case .instagram: return URL(string: "https://www.instagram.com/robots.txt")!
        case .x: return URL(string: "https://x.com/robots.txt")!
        }
    }

    private var referrer: String {
        switch platform {
        case .instagram: return "https://www.instagram.com/"
        case .x: return "https://x.com/"
        }
    }

    private var cookieDomain: String {
        switch platform {
        case .instagram: return ".instagram.com"
        case .x: return ".x.com"
        }
    }

    /** Headers that carry a cookie's value; the page reads the current one, since the site rotates them. */
    private var cookieHeaders: [String: String] {
        switch platform {
        case .instagram: return ["X-CSRFToken": "csrftoken"]
        case .x: return ["X-Csrf-Token": "ct0"]
        }
    }

    private func prepare() async throws {
        guard !ready else { return }
        attach()
        let store = web.configuration.websiteDataStore.httpCookieStore
        for (name, value) in initialCookies {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: cookieDomain,
                .path: "/",
                .secure: "TRUE",
                .expires: Date().addingTimeInterval(60 * 60 * 24 * 30),
            ]
            if name == "sessionid" || name == "auth_token" {
                properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
            }
            if let cookie = HTTPCookie(properties: properties) {
                await store.setCookie(cookie)
            }
        }
        try await load(page)
        ready = true
    }

    /**
     * WebKit slows down a web view that isn't on screen, so it sits in the
     * window, tiny, invisible and behind everything.
     */
    private func attach() {
        guard web.superview == nil else { return }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        window.insertSubview(web, at: 0)
    }

    func close() {
        navigation?.resume(throwing: CancellationError())
        navigation = nil
        web.stopLoading()
        web.navigationDelegate = nil
        web.removeFromSuperview()
    }

    private func load(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            navigation = continuation
            web.load(URLRequest(url: url))
            // A page that never finishes shouldn't hang a sync.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                self?.finishNavigation(SocialError.network("\(url.host ?? "The site") didn't load."))
            }
        }
    }

    private func finishNavigation(_ error: Error?) {
        guard let navigation else { return }
        self.navigation = nil
        if let error { navigation.resume(throwing: error) } else { navigation.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishNavigation(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishNavigation(SocialError.network(error.localizedDescription))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishNavigation(SocialError.network(error.localizedDescription))
    }

    func fetch(_ request: WebRequest) async throws -> WebResponse {
        try await prepare()
        let arguments: [String: Any] = [
            "url": request.url,
            "method": request.method,
            "headers": request.headers,
            "body": request.body ?? NSNull(),
            "cookieHeaders": cookieHeaders,
            "referrer": referrer,
        ]
        let result: Any?
        do {
            result = try await web.callAsyncJavaScript(Self.fetchScript, arguments: arguments, in: nil, contentWorld: .page)
        } catch {
            throw SocialError.network(Self.describe(error))
        }
        guard let reply = result as? [String: Any], let status = (reply["status"] as? NSNumber)?.intValue else {
            throw SocialError.network("The request didn't come back.")
        }
        var headers: [String: String] = [:]
        for (key, value) in reply["headers"] as? [String: Any] ?? [:] {
            headers[key] = "\(value)"
        }
        return WebResponse(
            url: reply["url"] as? String ?? request.url,
            status: status,
            headers: headers,
            body: Data((reply["body"] as? String ?? "").utf8)
        )
    }

    /** The cookies the site has set by now, to keep in the keychain. */
    func cookies() async -> [String: String] {
        let all = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        var out: [String: String] = [:]
        for cookie in all where platform.ownsCookieDomain(cookie.domain) {
            out[cookie.name] = cookie.value
        }
        return out
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if let message = ns.userInfo["WKJavaScriptExceptionMessage"] as? String { return message }
        return error.localizedDescription
    }

    private static let fetchScript = #"""
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 30000);
    try {
        const sent = new Headers();
        for (const [name, value] of Object.entries(headers)) sent.set(name, value);
        for (const [name, cookie] of Object.entries(cookieHeaders)) {
            const match = document.cookie.match(new RegExp('(?:^|;\\s*)' + cookie + '=([^;]*)'));
            if (match) sent.set(name, match[1]);
        }
        const init = { method, headers: sent, credentials: 'include', referrer, cache: 'no-store', signal: controller.signal };
        if (body !== null && body !== undefined && method !== 'GET') init.body = body;
        const response = await fetch(url, init);
        const text = await response.text();
        const received = {};
        response.headers.forEach((value, name) => { received[name] = value; });
        return { status: response.status, url: response.url, headers: received, body: text };
    } finally {
        clearTimeout(timer);
    }
    """#
}
