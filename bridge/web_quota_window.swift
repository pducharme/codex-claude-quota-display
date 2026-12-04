import AppKit
import WebKit

enum WebQuotaSite: String {
    case gemini
    case openAI = "openai-api-credits"
    case claudeConsole = "claude-console-credits"

    static let legacyOpenAIStore = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    var name: String {
        switch self { case .gemini: return "Gemini"; case .openAI: return "OpenAI Platform"; case .claudeConsole: return "Claude Console" }
    }
    var page: URL {
        switch self {
        case .gemini: return URL(string: "https://gemini.google.com/usage")!
        case .claudeConsole: return URL(string: "https://platform.claude.com/spending/billing")!
        case .openAI: return URL(string: "https://platform.openai.com/settings/organization/billing/credit-grants")!
        }
    }
    var domain: String {
        switch self { case .gemini: return "google.com"; case .openAI: return "openai.com"; case .claudeConsole: return "claude.com" }
    }
    func isQuotaPage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == page.host, url.port == nil || url.port == 443 else { return false }
        if self == .gemini {
            return url.path.range(of: #"^/(u/[0-9]+/)?usage/?$"#, options: .regularExpression) != nil
        }
        if self == .claudeConsole, ["/settings/billing", "/settings/billing/"].contains(url.path) { return true }
        return url.path == page.path || url.path == page.path + "/"
    }
    var sessionKey: String { "webQuotaSession." + rawValue }
    var cacheName: String { self == .gemini ? "gemini-quotas.json" : rawValue + ".json" }
}

enum WebQuotaReading {
    case quota([String: Any])
    case signIn
    case unavailable(String)
}

@MainActor
final class WebQuotaWindow: NSWindowController, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate, WKScriptMessageHandler {
    private let site: WebQuotaSite
    private let web: WKWebView
    private let session: UUID
    private let reader: String
    private let report: (WebQuotaReading) -> Void
    private var readTask: Task<Void, Never>?
    private var urlObservation: NSKeyValueObservation?
    private var popup: NSWindow?
    private var valid = true
    private var interactive = false

    init(site: WebQuotaSite, session: UUID, reader: String, observer: String? = nil, report: @escaping (WebQuotaReading) -> Void) {
        self.site = site
        self.session = session
        self.reader = reader
        self.report = report
        let configuration = WKWebViewConfiguration()
        if #available(macOS 14, *), site == .claudeConsole {
            // The billing screen hydrates on a timer, including during unattended refreshes.
            configuration.preferences.inactiveSchedulingPolicy = .none
        }
        if #available(macOS 14, *), session != WebQuotaSite.legacyOpenAIStore {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: session)
        } else {
            configuration.websiteDataStore = .default()
        }
        if let observer {
            configuration.userContentController.addUserScript(WKUserScript(source: observer, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 720), configuration: configuration)
        let panel = NSWindow(contentRect: web.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = site.name
        panel.contentView = web
        panel.center()
        super.init(window: panel)
        if site != .gemini { configuration.userContentController.add(self, name: site == .openAI ? "openAICredits" : "claudeCredits") }
        urlObservation = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.valid, !self.web.isLoading, self.site.isQuotaPage(self.web.url) else { return }
                self.readPage()
            }
        }
        web.navigationDelegate = self
        web.uiDelegate = self
        panel.delegate = self
        let button = NSButton(title: site == .gemini ? "Afficher les quotas" : "Afficher la facturation", target: self, action: #selector(loadPage))
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = button
        accessory.layoutAttribute = .right
        panel.addTitlebarAccessoryViewController(accessory)
    }
    required init?(coder: NSCoder) { nil }

    func refresh(show: Bool) {
        guard valid else { return }
        if show {
            if site != .gemini {
                setStatus("Choisissez votre organisation, puis affichez la facturation.")
            }
            NSApp.activate(ignoringOtherApps: true)
            showWindow(nil)
            window?.makeKeyAndOrderFront(nil)
        }
        if interactive && window?.isVisible == true && (web.isLoading || !site.isQuotaPage(web.url)) { return }
        interactive = window?.isVisible == true
        if !web.isLoading { loadPage() }
    }

    @objc private func loadPage() {
        guard valid else { return }
        readTask?.cancel()
        var target = site.page
        if site == .gemini, let path = UserDefaults.standard.string(forKey: site.sessionKey + ".path"),
           let saved = URL(string: path, relativeTo: site.page)?.absoluteURL, site.isQuotaPage(saved) {
            target = saved
        }
        web.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25))
    }

    func invalidate() {
        valid = false
        urlObservation?.invalidate()
        for name in ["openAICredits", "claudeCredits"] { web.configuration.userContentController.removeScriptMessageHandler(forName: name) }
        readTask?.cancel()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.stopLoading()
        popup?.close()
        popup = nil
        close()
    }

    func windowWillClose(_ notification: Notification) {
        interactive = false
        popup?.close()
        popup = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard valid else { decisionHandler(.cancel); return }
        guard action.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
        guard let url = action.request.url, url.scheme == "https", url.user == nil, url.password == nil else {
            decisionHandler(.cancel); return
        }
        if !interactive && url.host != site.page.host {
            decisionHandler(.cancel)
            report(.signIn)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === web { readTask?.cancel() }
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        let title = "\(site.name) — \(webView.url?.host ?? "")"
        if webView === web { window?.title = title } else { popup?.title = title }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard valid, webView === web else { return }
        guard site.isQuotaPage(web.url) else {
            if !interactive || web.url?.host == "accounts.google.com" { report(.signIn) }
            return
        }
        readPage()
    }

    private func readPage() {
        readTask?.cancel()
        guard site != .openAI else { return }
        readTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // The billing or usage data may appear after the document's load event.
            let attempts = self.site == .claudeConsole ? 25 : 10
            for attempt in 0..<attempts {
                guard !Task.isCancelled, self.valid, self.site.isQuotaPage(self.web.url) else { return }
                do {
                    let result = try await self.web.callAsyncJavaScript(self.reader, arguments: [:], in: nil, contentWorld: .defaultClient)
                    guard !Task.isCancelled, self.valid, self.site.isQuotaPage(self.web.url) else { return }
                    if let result = result as? [String: Any] {
                        if result["signIn"] as? Bool == true { self.report(.signIn); return }
                        if self.site == .gemini, let path = self.web.url?.path,
                           UserDefaults.standard.string(forKey: self.site.sessionKey) == self.session.uuidString {
                            UserDefaults.standard.set(path, forKey: self.site.sessionKey + ".path")
                        }
                        self.report(.quota(result))
                        return
                    }
                } catch { if Task.isCancelled { return } }
                if attempt + 1 < attempts { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            }
            guard !Task.isCancelled, self.valid else { return }
            self.report(.unavailable("Les données attendues ne figurent pas dans la page de \(self.site.name)."))
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        guard valid, site != .gemini, message.webView === web, message.frameInfo.isMainFrame,
              message.name == (site == .openAI ? "openAICredits" : "claudeCredits"),
              origin.protocol == "https", origin.host == site.page.host, [0, 443].contains(origin.port),
              site.isQuotaPage(web.url), let body = message.body as? [String: Any] else { return }
        readTask?.cancel()
        report(.quota(body))
    }

    func setStatus(_ text: String) { window?.subtitle = text }
    private func failed(_ error: Error) {
        guard valid, (error as NSError).code != NSURLErrorCancelled else { return }
        report(.unavailable("Le chargement de \(site.name) a échoué."))
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard valid, interactive, navigationAction.targetFrame == nil else { return nil }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 620, height: 740), configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        popup?.close()
        let panel = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        popup = panel
        return view
    }
    func webViewDidClose(_ webView: WKWebView) {
        guard popup?.contentView === webView else { return }
        popup?.close()
        popup = nil
    }
}
