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
 * Instagram through a hidden browser, two ways:
 *
 * - Requests (reading the lists) are sent from inside a web view on the
 *   platform's own site with fetch(). To the platform they're Safari's own,
 *   with its cookies (the session ones too, which a page's script can't even
 *   read), headers and connection. Instagram turns away anything less.
 * - Actions (unfollow, remove) happen on the website's pages themselves: a
 *   second web view opens the page and a script taps the buttons, so
 *   Instagram's own code sends whatever its current request is.
 *
 * Both web views share one private cookie jar, filled from the keychain.
 */
final class WebTransport: HTTPTransport, PageDriver, @unchecked Sendable {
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

    func run(_ script: String, at url: URL, arguments: [String: String]) async throws -> JSON {
        let text = try await box.runPage(script, at: url, arguments: arguments)
        guard let json = try? JSON(data: Data(text.utf8)) else {
            throw SocialError.decoding("the page script answered something unreadable")
        }
        return json
    }
}

/** Holds the web views for a transport; made on first use, on the main actor. */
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
    func runPage(_ script: String, at url: URL, arguments: [String: String]) async throws -> String {
        try await current().runPage(script, at: url, arguments: arguments)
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

/** The hidden web views themselves. */
@MainActor
final class WebSession: NSObject, WKNavigationDelegate {
    let platform: Platform
    private let initialCookies: [String: String]
    /** Sends requests; sits on a small page of the site. */
    private let web: WKWebView
    /** Opens the site's pages for actions; made the first time one is needed. */
    private var pageWeb: WKWebView?
    private var ready = false

    private struct Pending {
        let token: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    /** Navigations being waited for, by web view. */
    private var pending: [ObjectIdentifier: Pending] = [:]

    init(platform: Platform, cookies: [String: String]) {
        self.platform = platform
        self.initialCookies = cookies
        let config = WKWebViewConfiguration()
        // Its own private cookie jar, filled from the keychain: accounts never mix.
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        super.init()
        Self.hide(web)
        web.navigationDelegate = self
    }

    private static func hide(_ view: WKWebView) {
        view.customUserAgent = KSocialHTTP.userAgent
        view.isUserInteractionEnabled = false
        view.alpha = 0.01
        view.accessibilityElementsHidden = true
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
        attach(web)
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
        try await load(page, in: web)
        ready = true
    }

    /**
     * WebKit slows down a web view that isn't on screen, so each sits in the
     * window, invisible and behind everything.
     */
    private func attach(_ view: WKWebView) {
        guard view.superview == nil else { return }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        window.insertSubview(view, at: 0)
    }

    func close() {
        for (_, waiting) in pending { waiting.continuation.resume(throwing: CancellationError()) }
        pending = [:]
        for view in [web, pageWeb].compactMap({ $0 }) {
            view.stopLoading()
            view.navigationDelegate = nil
            view.removeFromSuperview()
        }
        pageWeb = nil
    }

    // MARK: - Navigation

    private func load(_ url: URL, in view: WKWebView) async throws {
        let key = ObjectIdentifier(view)
        let token = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pending[key]?.continuation.resume(throwing: CancellationError())
            pending[key] = Pending(token: token, continuation: continuation)
            view.load(URLRequest(url: url))
            // A page that never finishes shouldn't hang a sync or a batch.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                self?.finish(key, token: token, SocialError.network("\(url.host ?? "The site") didn't load."))
            }
        }
    }

    private func finish(_ key: ObjectIdentifier, token: UUID? = nil, _ error: Error?) {
        guard let waiting = pending[key], token == nil || waiting.token == token else { return }
        pending[key] = nil
        if let error { waiting.continuation.resume(throwing: error) } else { waiting.continuation.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(ObjectIdentifier(webView), nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    private func failed(_ webView: WKWebView, _ error: Error) {
        // A redirect cancels the first load and starts another; wait for that one.
        if (error as NSError).code == NSURLErrorCancelled { return }
        finish(ObjectIdentifier(webView), SocialError.network(error.localizedDescription))
    }

    // MARK: - Requests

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

    // MARK: - Pages

    private func makePageWeb() -> WKWebView {
        let config = WKWebViewConfiguration()
        // The same cookie jar as the request web view: the same signed-in session.
        config.websiteDataStore = web.configuration.websiteDataStore
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        config.userContentController.addUserScript(
            WKUserScript(source: Self.watchScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
        )
        // A phone-sized page, so the site lays out as it does in Safari on the iPhone.
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        Self.hide(view)
        view.navigationDelegate = self
        return view
    }

    /** Opens a page and runs a script in it; the script returns a JSON string. */
    func runPage(_ script: String, at url: URL, arguments: [String: String]) async throws -> String {
        try await prepare()
        let view = pageWeb ?? makePageWeb()
        pageWeb = view
        attach(view)
        try await load(url, in: view)
        let result: Any?
        do {
            // Its own script world: the page's code can't see or change it, but it shares the page itself.
            result = try await view.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .defaultClient)
        } catch {
            throw SocialError.decoding("the page script stopped: \(Self.describe(error))")
        }
        guard let text = result as? String else {
            throw SocialError.decoding("the page script didn't answer")
        }
        return text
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

    /**
     * Runs in the page before the site's own code and only watches: the
     * POSTs the site makes (address, request name, status) are noted on the
     * page, where the action scripts read them for the request log.
     */
    private static let watchScript = #"""
    (function () {
        if (window.__ksocialWatching) return;
        window.__ksocialWatching = true;
        const seen = [];
        const nameIn = (body) => {
            try {
                const s = typeof body === 'string' ? body : (body instanceof URLSearchParams ? body.toString() : '');
                const m = s.match(/fb_api_req_friendly_name=([^&]+)/);
                return m ? decodeURIComponent(m[1]) : '';
            } catch (e) { return ''; }
        };
        const note = (method, url, status, name) => {
            try {
                const u = new URL(url, location.href);
                if (method === 'GET' || u.origin !== location.origin) return;
                seen.push({ m: method, p: u.pathname, s: status, n: name || '' });
                if (seen.length > 20) seen.shift();
                document.documentElement.setAttribute('data-ksocial-requests', JSON.stringify(seen));
            } catch (e) {}
        };
        const open = XMLHttpRequest.prototype.open;
        const setHeader = XMLHttpRequest.prototype.setRequestHeader;
        const send = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
            this.__ksocial = { m: String(method).toUpperCase(), u: String(url), n: '' };
            return open.apply(this, arguments);
        };
        XMLHttpRequest.prototype.setRequestHeader = function (name, value) {
            if (this.__ksocial && String(name).toLowerCase() === 'x-fb-friendly-name') this.__ksocial.n = String(value);
            return setHeader.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function (body) {
            const r = this.__ksocial;
            if (r) {
                if (!r.n) r.n = nameIn(body);
                this.addEventListener('loadend', () => note(r.m, r.u, this.status, r.n));
            }
            return send.apply(this, arguments);
        };
        const originalFetch = window.fetch;
        window.fetch = function (input, init) {
            const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
            const url = typeof input === 'string' ? input : ((input && input.url) || String(input));
            const result = originalFetch.apply(this, arguments);
            if (method !== 'GET') {
                let name = nameIn(init && init.body);
                try {
                    const h = init && init.headers;
                    const header = h && (typeof h.get === 'function' ? h.get('x-fb-friendly-name') : (h['X-FB-Friendly-Name'] || h['x-fb-friendly-name']));
                    if (header) name = String(header);
                } catch (e) {}
                result.then((r) => note(method, url, r.status, name), () => note(method, url, 0, name));
            }
            return result;
        };
    })();
    """#
}
