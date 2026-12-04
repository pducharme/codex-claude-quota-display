import AppKit
import CommonCrypto
import Darwin
import Foundation
import JavaScriptCore
import LocalAuthentication
import Security
import SQLite3
import Sparkle
import WebKit

private func openAICreditSnapshot(_ body: Any, now: Int = Int(Date().timeIntervalSince1970)) -> [String: Any]? {
    guard let body = body as? [String: Any],
          let organization = body["organization_id"] as? String,
          organization.range(of: #"\Aorg-[A-Za-z0-9]{1,124}\z"#, options: .regularExpression) != nil,
          let grants = body["grants"] as? [[String: Any]], grants.count <= 1000 else { return nil }
    var filtered: [[String: Any]] = []
    for grant in grants {
        guard let id = grant["id"] as? String else { return nil }
        guard id.hasPrefix("chatgpt_api_credits_promo_") else { continue }
        // The billing table can retain an inactive, exhausted promotion with no expiry.
        // Such a row has no remaining credit and no current monthly window.
        if grant["expires_at"] == nil || grant["expires_at"] is NSNull,
           let initial = grant["grant_amount"] as? NSNumber, let used = grant["used_amount"] as? NSNumber,
           CFGetTypeID(initial) != CFBooleanGetTypeID(), CFGetTypeID(used) != CFBooleanGetTypeID(),
           initial.doubleValue.isFinite, (0...1e12).contains(initial.doubleValue),
           used.doubleValue == initial.doubleValue { continue }
        var entry: [String: Any] = [:]
        for field in ["grant_amount", "used_amount", "effective_at", "expires_at"] {
            let maximum = field.hasSuffix("_at") ? Double(UInt32.max) : 1e12
            guard let number = grant[field] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, number.doubleValue >= 0, number.doubleValue <= maximum else { return nil }
            entry[field] = number
        }
        guard (entry["used_amount"] as! NSNumber).doubleValue <= (entry["grant_amount"] as! NSNumber).doubleValue,
              (entry["effective_at"] as! NSNumber).doubleValue < (entry["expires_at"] as! NSNumber).doubleValue else { return nil }
        for field in ["is_scheduled", "is_held_for_prepaid_transition"] {
            guard let flag = grant[field] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
            entry[field] = flag.boolValue
        }
        filtered.append(entry)
    }
    return ["updated_at": now, "organization_id": organization, "grants": filtered]
}

private enum OpenAICreditsCapture {
    // shortcut: observe Platform's private billing response until OpenAI offers a public grants API.
    static let captureScript = #"""
    (() => {
      if (location.origin !== "https://platform.openai.com") return;
      const originalFetch = window.fetch;
      window.fetch = function(input, init) {
        const pending = originalFetch.apply(this, arguments);
        pending.then(response => {
          if (!/^\/settings\/organization\/billing\/credit-grants\/?$/.test(location.pathname)) return;
          const url = new URL(input instanceof Request ? input.url : input, location.href);
          const method = init?.method || (input instanceof Request ? input.method : "GET");
          if (method.toUpperCase() !== "GET" || url.href !== "https://api.openai.com/v1/dashboard/billing/credit_grants" || response.status !== 200) return;
          const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
          const organization_id = headers.get("OpenAI-Organization") || response.headers.get("OpenAI-Organization");
          response.clone().text().then(text => {
            if (new TextEncoder().encode(text).byteLength > 1048576) return;
            const body = JSON.parse(text);
            if (!Array.isArray(body.grants?.data) || body.grants.data.length > 1000) return;
            const inactive = grant => ["inactive", "voided", "revoked"].includes(grant.status)
              || (Number.isFinite(grant.voided_at) && grant.voided_at > 0 && grant.voided_at <= Date.now() / 1000);
            const grants = body.grants.data.filter(grant => !inactive(grant)).map(grant => Object.fromEntries(
              ["id", "grant_amount", "used_amount", "effective_at", "expires_at", "is_scheduled", "is_held_for_prepaid_transition"].map(key => [key, grant[key]])));
            window.webkit.messageHandlers.openAICredits.postMessage({organization_id, grants});
          }).catch(() => {});
        }).catch(() => {});
        return pending;
      };
    })();
    """#
}

private final class DesignerWindow: NSWindowController, WKNavigationDelegate {
    private let webView: WKWebView
    private let origin: URL
    init(request: URLRequest) {
        origin = request.url!
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        panel.title = "Designer — Quota Display"
        panel.minSize = NSSize(width: 740, height: 560)
        panel.contentView = webView
        panel.center()
        super.init(window: panel)
        webView.navigationDelegate = self
        webView.load(request)
    }
    required init?(coder: NSCoder) { nil }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url, url.scheme == "https",
           url.host == "pducharme.github.io", url.path.hasPrefix("/codex-claude-quota-display/") {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel); return
        }
        guard let url = navigationAction.request.url, url.scheme == origin.scheme,
              url.host == origin.host, url.port == origin.port, url.path.hasPrefix("/designer") else {
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Designer indisponible"
        alert.informativeText = "Vérifiez que le Companion source est en ligne et dispose de la version avec Designer."
        alert.beginSheetModal(for: window)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if let response = navigationResponse.response as? HTTPURLResponse, response.statusCode != 200 {
            if let window {
                let alert = NSAlert()
                alert.messageText = "Designer indisponible sur la source"
                alert.informativeText = response.statusCode == 401
                    ? "Vérifiez la clé API dans les réglages de connexion."
                    : "Installez Quota Display 1.1.0 ou une version plus récente sur le Mac source, puis rouvrez le Designer."
                alert.beginSheetModal(for: window)
            }
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }
}

private func consoleCreditSnapshot(_ body: Any, now: Int = Int(Date().timeIntervalSince1970)) -> [String: Any]? {
    guard let body = body as? [String: Any] else { return nil }
    let rendered = body["source"] as? String == "billing_page"
    let organization = (body["organization_id"] as? String).flatMap { UUID(uuidString: $0) }
    guard rendered || organization != nil,
          let source = body["credits"] as? [String: Any], source["currency"] as? String == "USD",
          let purchased = source["amount_without_scoped_credits"] as? NSNumber,
          CFGetTypeID(purchased) != CFBooleanGetTypeID(), purchased.doubleValue.isFinite,
          purchased.doubleValue >= 0, purchased.doubleValue <= 1e14,
          purchased.doubleValue.rounded() == purchased.doubleValue,
          let tranches = source["promo_tranches"] as? [[String: Any]], tranches.count <= 1000 else { return nil }
    var filtered: [[String: Any]] = []
    for tranche in tranches {
        guard tranche["currency"] as? String == "USD",
              let remaining = tranche["remaining_amount_minor_units"] as? NSNumber,
              let granted = tranche["granted_amount_minor_units"] as? NSNumber,
              [remaining, granted].allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID()
                  && $0.doubleValue.isFinite && $0.doubleValue >= 0 && $0.doubleValue <= 1e14
                  && $0.doubleValue.rounded() == $0.doubleValue }), remaining.doubleValue <= granted.doubleValue else { return nil }
        let expiry = tranche["expires_at"] as? String
        guard expiry.flatMap({ epoch(fromISO8601: $0) }) != nil || (rendered && expiry == nil) else { return nil }
        var row: [String: Any] = ["currency": "USD", "remaining_amount_minor_units": remaining,
                                  "granted_amount_minor_units": granted, "program_id": tranche["program_id"] as? String == "subscription_api_credit" ? "subscription_api_credit" : "other"]
        row["expires_at"] = expiry
        if rendered, let day = tranche["expires_on"] as? String,
           day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil { row["expires_on"] = day }
        filtered.append(row)
    }
    var result: [String: Any] = ["updated_at": now, "currency": "USD", "amount_without_scoped_credits": purchased, "promo_tranches": filtered]
    result["organization_id"] = organization?.uuidString.lowercased()
    if rendered { result["source"] = "billing_page" }
    return result
}

private final class QuotaDiagnostics {
    static let shared = QuotaDiagnostics()
    static let disabledURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Quota Display/diagnostics-disabled")
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()
    private let lock = NSLock()
    private var lastSent: [String: Date] = [:]
    private var retryAt = Date.distantPast
    private let started = Date()
    private let sessionID = UUID().uuidString

    static func failure(_ error: Error?, status: Int? = nil) -> String {
        if let error = error as? ClaudeDesktopError {
            switch error {
            case .unavailable: return "credential_unavailable"
            case .keychain(let code): return "keychain_\(code)"
            case .invalidData: return "credential_invalid"
            case .noAccount: return "credential_missing_or_expired"
            case .http(let code): return "http_\(code)"
            }
        }
        if let error = error as NSError? {
            // Never include localizedDescription/userInfo: they can contain tokens, URLs and paths.
            let domain = [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain].contains(error.domain)
                ? error.domain : "other"
            return "\(domain)_\(error.code)"
        }
        return status.map { "http_\($0)" } ?? "invalid_response"
    }

    static func providerFailure(_ operation: String, failure: String) -> [String: Any]? {
        // Only this call site represents a provider HTTP response. Never parse error prose.
        guard operation == "claude_usage", failure.hasPrefix("http_") else { return nil }
        let digits = failure.dropFirst(5)
        guard digits.utf8.count == 3, digits.utf8.allSatisfy({ 48...57 ~= $0 }),
              let status = Int(digits), 100...599 ~= status else { return nil }
        let reason: String
        switch status {
        case 401, 403: reason = "authentication_required"
        case 429: reason = "rate_limited"
        case 500...599: reason = "service_unavailable"
        case 400: reason = "invalid_request"
        case 405: reason = "unsupported_operation"
        default: reason = "unknown"
        }
        return ["stage": "quota_read", "transport": "http", "http_status": status, "reason": reason]
    }

    func event(_ operation: String, failure: String, remote: Bool, age: Int? = nil) -> [String: Any] {
        var extra: [String: Any] = ["session": sessionID, "uptime_seconds": max(0, Int(Date().timeIntervalSince(started)))]
        if let age { extra["last_success_age_seconds"] = max(0, age) }
        var contexts: [String: Any] = ["os": ["name": "macOS", "version": ProcessInfo.processInfo.operatingSystemVersionString]]
        if let providerFailure = Self.providerFailure(operation, failure: failure) {
            contexts["provider_failure"] = providerFailure
        }
        return [
            "event_id": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            "timestamp": Date().timeIntervalSince1970, "platform": "other", "level": "error",
            "environment": "production", "logger": "quota-display.companion",
            "release": "quota-display@\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development")",
            "message": "\(operation): \(failure)", "fingerprint": ["companion", operation, failure],
            "tags": ["component": "companion", "operation": operation, "source_mode": remote ? "remote" : "local"],
            "contexts": contexts,
            "extra": extra,
        ]
    }

    func capture(_ operation: String, failure: String, remote: Bool, age: Int? = nil) {
        guard !FileManager.default.fileExists(atPath: Self.disabledURL.path),
              !CommandLine.arguments.contains("--self-test") else { return }
        let now = Date()
        let key = "\(operation):\(failure):\(remote)"
        lock.lock()
        let allowed = now >= retryAt && now.timeIntervalSince(lastSent[key] ?? .distantPast) >= 900
        if allowed { lastSent[key] = now }
        lock.unlock()
        guard allowed else { return }
        var request = URLRequest(url: URL(string: "https://glitchtip.bestnetwork.cloud/api/5/store/")!, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Public ingestion key; no management credential is shipped.
        request.setValue("Sentry sentry_version=7, sentry_key=6825de160b8646f48e7ec8a1bfd3b943", forHTTPHeaderField: "X-Sentry-Auth")
        request.httpBody = try? JSONSerialization.data(withJSONObject: event(operation, failure: failure, remote: remote, age: age))
        session.dataTask(with: request) { [weak self] _, response, error in
            let http = response as? HTTPURLResponse
            guard error != nil || http?.statusCode != 200, let self else { return }
            let delay = http?.statusCode == 429
                ? max(900, Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 900) : 60
            self.lock.lock()
            self.retryAt = Date().addingTimeInterval(delay)
            self.lock.unlock()
            // ponytail: drop failed diagnostics; collection never delays quota refreshes.
        }.resume()
    }
}

private func quotaFreshnessFailures(_ data: Data) -> [(operation: String, age: Int)] {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let now = root["server_time"] as? Int, now >= 0 else { return [] }
    func age(_ value: Any?) -> Int? {
        guard let timestamp = value as? Int, timestamp >= 0, timestamp <= now else { return nil }
        return now - timestamp
    }
    let refresh = root["refresh"] as? [String: Any] ?? [:]
    let interval = min(3600, max(60, refresh["interval_seconds"] as? Int ?? 300))
    var failures: [(operation: String, age: Int)] = []
    if refresh["active"] as? Bool == true, let elapsed = age(refresh["started_at"]), elapsed > 120 {
        failures.append(("refresh_stalled", elapsed))
    }
    if let elapsed = age(refresh["completed_at"]), elapsed > max(900, interval * 3) {
        failures.append(("refresh_overdue", elapsed))
    }
    let providers = root["providers"] as? [String: [String: Any]] ?? [:]
    let display = root["display"] as? [String: Any] ?? [:]
    for provider in ["codex", "claude"] where display[provider] as? Bool != false {
        guard let value = providers[provider] else { continue }
        // The bridge reports this incident once; the connection remains visibly unavailable.
        if value["error_reason"] as? String == "authentication_required" { continue }
        let status = value["status"] as? String
        let elapsed = age(value["updated_at"]) ?? 0
        if status == "error" || elapsed > max(900, interval * 3) {
            failures.append(("\(provider)_quotas_stale", elapsed))
        }
    }
    return failures
}

private func quotaTimer(interval: TimeInterval, action: @escaping (Timer) -> Void) -> Timer {
    let timer = Timer(timeInterval: interval, repeats: true, block: action)
    RunLoop.main.add(timer, forMode: .common)
    RunLoop.main.add(timer, forMode: .eventTracking)
    return timer
}

private let quotaSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.waitsForConnectivity = true
    configuration.timeoutIntervalForRequest = 20
    configuration.timeoutIntervalForResource = 45
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
}()

private func quotaRetryDelay(error: Error?, attempt: Int) -> TimeInterval? {
    guard attempt >= 0, attempt < 2, let error = error as? URLError,
          [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
           .networkConnectionLost, .timedOut].contains(error.code) else { return nil }
    return TimeInterval((attempt + 1) * 5)
}

private struct CommandResult {
    let status: Int32
    let output: String
}

private struct AuthState {
    let connected: Bool
    let label: String
}

private func applicationMenu() -> NSMenu {
    let main = NSMenu()
    let editItem = NSMenuItem(title: "Édition", action: nil, keyEquivalent: "")
    let edit = NSMenu(title: "Édition")
    edit.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = edit
    main.addItem(editItem)
    return main
}

private struct ClaudeDesktopCredential {
    let accessToken: String
    let expiresAt: Date
    var organization: String? = nil
    var sessionKey: String? = nil
}

private enum ClaudeDesktopError: LocalizedError {
    case unavailable
    case keychain(OSStatus)
    case invalidData
    case noAccount
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Les données de connexion de Claude Desktop sont introuvables."
        case .keychain(let status):
            return status == errSecInteractionNotAllowed
                ? "L’accès au trousseau doit être autorisé de nouveau."
                : "Le trousseau a refusé l’accès à Claude Safe Storage (\(status))."
        case .invalidData:
            return "Les données de connexion de Claude Desktop ne sont pas reconnues."
        case .noAccount:
            return "Aucun compte Claude Desktop actif avec un jeton valide n’a été trouvé."
        case .http(let status):
            return "Anthropic a refusé la lecture des quotas (HTTP \(status))."
        }
    }
}

private var claudeDesktopDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claude")
}

private var claudeDesktopConfigURL: URL {
    claudeDesktopDirectory.appendingPathComponent("config.json")
}

private var claudeDesktopCookieURLs: [URL] {
    ["Cookies", "Network/Cookies"].map(claudeDesktopDirectory.appendingPathComponent)
}

private func claudeDesktopHasCredentialMaterial() -> Bool {
    guard
        let data = try? Data(contentsOf: claudeDesktopConfigURL),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        root["oauth:tokenCache"] is String || root["oauth:tokenCacheV2"] is String
    else { return false }
    return claudeDesktopCookieURLs.contains { FileManager.default.fileExists(atPath: $0.path) }
}

private func safeStorageKey(service: String, account: String, allowPrompt: Bool) throws -> Data {
    let context = LAContext()
    context.interactionNotAllowed = !allowPrompt
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
        kSecUseAuthenticationContext as String: context,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess, let data = result as? Data else {
        throw ClaudeDesktopError.keychain(status)
    }
    return data
}

private func claudeDesktopKey(from password: Data) throws -> Data {
    let salt = Data("saltysalt".utf8)
    var key = Data(count: kCCKeySizeAES128)
    let keyCount = key.count
    let status = key.withUnsafeMutableBytes { keyBytes in
        password.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.bindMemory(to: Int8.self).baseAddress,
                    password.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    1003,
                    keyBytes.bindMemory(to: UInt8.self).baseAddress,
                    keyCount
                )
            }
        }
    }
    guard status == kCCSuccess else { throw ClaudeDesktopError.invalidData }
    return key
}

private func decryptClaudeDesktop(_ encrypted: Data, key: Data) throws -> Data {
    guard encrypted.starts(with: Data("v10".utf8)) else {
        throw ClaudeDesktopError.invalidData
    }
    let payload = encrypted.dropFirst(3)
    let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
    var output = Data(count: payload.count + kCCBlockSizeAES128)
    var outputLength = 0
    let capacity = output.count
    let status = output.withUnsafeMutableBytes { outputBytes in
        payload.withUnsafeBytes { payloadBytes in
            key.withUnsafeBytes { keyBytes in
                iv.withUnsafeBytes { ivBytes in
                    CCCrypt(
                        CCOperation(kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress,
                        key.count,
                        ivBytes.baseAddress,
                        payloadBytes.baseAddress,
                        payload.count,
                        outputBytes.baseAddress,
                        capacity,
                        &outputLength
                    )
                }
            }
        }
    }
    guard status == kCCSuccess else { throw ClaudeDesktopError.invalidData }
    output.count = outputLength
    return output
}

private func sha256(_ data: Data) -> Data {
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    data.withUnsafeBytes { bytes in
        _ = CC_SHA256(bytes.baseAddress, CC_LONG(bytes.count), &digest)
    }
    return Data(digest)
}

private func chromiumCookie(_ name: String, key: Data, urls: [URL], hosts: [String]) -> String? {
    guard !hosts.isEmpty else { return nil }
    for url in urls where FileManager.default.fileExists(atPath: url.path) {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(database)
            continue
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 500)
        let placeholders = Array(repeating: "?", count: hosts.count).joined(separator: ",")
        let sql = "SELECT host_key, value, encrypted_value FROM cookies WHERE name=? AND host_key IN (\(placeholders)) ORDER BY last_update_utc DESC LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            continue
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in ([name] + hosts).enumerated() {
            _ = value.withCString { sqlite3_bind_text(statement, Int32(index + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        }
        guard sqlite3_step(statement) == SQLITE_ROW else { continue }
        guard let host = sqlite3_column_text(statement, 0).map({ String(cString: $0) }) else { continue }
        if
            let text = sqlite3_column_text(statement, 1).map({ String(cString: $0) }),
            !text.isEmpty
        {
            return text
        }
        guard let bytes = sqlite3_column_blob(statement, 2) else { continue }
        let encrypted = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
        guard let decrypted = try? decryptClaudeDesktop(encrypted, key: key) else { continue }
        let prefix = sha256(Data(host.utf8))
        guard
            decrypted.starts(with: prefix),
            let text = String(data: decrypted.dropFirst(prefix.count), encoding: .utf8),
            !text.isEmpty
        else { continue }
        return text
    }
    return nil
}

private func claudeDesktopCookie(_ name: String, key: Data) -> String? {
    chromiumCookie(name, key: key, urls: claudeDesktopCookieURLs, hosts: [".claude.ai", "claude.ai"])
}

private func chromeProfileName(_ value: Any?) -> String? {
    guard let name = value as? String,
          name == "Default" || name.range(of: #"\AProfile [0-9]+\z"#, options: .regularExpression) != nil else { return nil }
    return name
}

private var chromeConsoleDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome")
}

private var chromeConsoleBookmarkURL: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Quota Display/chrome-console-cookies.bookmark")
}

private func isChromeCookieURL(_ url: URL) -> Bool {
    let root = chromeConsoleDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
    let path = url.resolvingSymlinksInPath().standardizedFileURL.path
    guard path.hasPrefix(root) else { return false }
    let parts = String(path.dropFirst(root.count)).split(separator: "/").map(String.init)
    guard let profile = parts.first, chromeProfileName(profile) != nil else { return false }
    return Array(parts.dropFirst()) == ["Cookies"] || Array(parts.dropFirst()) == ["Network", "Cookies"]
}

private func loadChromeQuotaCookies(provider: String, bookmarkURL: URL, allowPrompt: Bool) throws -> String {
    guard provider == "grok",
          let encoded = try? String(contentsOf: bookmarkURL, encoding: .utf8),
          let bookmark = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw ClaudeDesktopError.unavailable }
    var stale = false
    let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
    guard !stale, isChromeCookieURL(url) else { throw ClaudeDesktopError.unavailable }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let key = try claudeDesktopKey(from: safeStorageKey(service: "Chrome Safe Storage", account: "Chrome", allowPrompt: allowPrompt))
    let names = ["sso", "sso-rw", "cf_clearance"]
    let hosts = ["grok.com", ".grok.com"]
    var cookies: [String: String] = [:]
    for name in names {
        if let value = chromiumCookie(name, key: key, urls: [url], hosts: hosts), value.utf8.count <= 16384,
           value.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 59 }) { cookies[name] = value }
    }
    guard cookies["sso"] != nil else { throw ClaudeDesktopError.noAccount }
    return names.compactMap { name in cookies[name].map { "\(name)=\($0)" } }.joined(separator: "; ")
}

private func webQuotaScript() throws -> String {
    let source = Bundle.main.url(forResource: "web-providers", withExtension: "js")
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("chrome-extension/web-providers.js")
    return try String(contentsOf: source, encoding: .utf8).replacingOccurrences(of: "export ", with: "")
}

private func parseWebQuota(_ function: String, arguments: [Any]) throws -> [String: Any] {
    guard ["parseGeminiUsage", "parseGrokUsage"].contains(function), let context = JSContext() else { throw ClaudeDesktopError.invalidData }
    context.evaluateScript(try webQuotaScript())
    guard context.exception == nil, let result = context.objectForKeyedSubscript(function)?.call(withArguments: arguments)?.toDictionary() as? [String: Any],
          context.exception == nil else { throw ClaudeDesktopError.invalidData }
    return result
}

private func decodedClaudeDesktopCache(_ value: Any?, key: Data) -> [String: Any]? {
    guard
        let encoded = value as? String,
        let encrypted = Data(base64Encoded: encoded),
        let decrypted = try? decryptClaudeDesktop(encrypted, key: key)
    else { return nil }
    return try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any]
}

private func bestClaudeDesktopCredential(
    in cache: [String: Any]?, organization: String,
    now: Date = Date()
) -> ClaudeDesktopCredential? {
    guard let cache else { return nil }
    let marker = ":https://api.anthropic.com:"
    let minimumExpiry = now.addingTimeInterval(120).timeIntervalSince1970 * 1000
    var candidates: [(rank: Int, value: ClaudeDesktopCredential)] = []
    for (cacheKey, raw) in cache {
        guard
            cacheKey.lowercased().contains(organization),
            let markerRange = cacheKey.range(of: marker),
            let entry = raw as? [String: Any],
            let token = entry["token"] as? String,
            !token.isEmpty,
            let expiry = (entry["expiresAt"] as? NSNumber)?.doubleValue,
            expiry > minimumExpiry
        else { continue }
        let scopes = cacheKey[markerRange.upperBound...]
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard scopes.contains("user:profile") else { continue }
        let clientID = String(cacheKey[..<markerRange.lowerBound].split(separator: ":").first ?? "")
        let inference = scopes.contains("user:inference")
        let production = clientID == "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
        candidates.append((
            (production && inference ? 100 : 0) + (inference ? 10 : 0) + scopes.count,
            ClaudeDesktopCredential(
                accessToken: token,
                expiresAt: Date(timeIntervalSince1970: expiry / 1000)
            )
        ))
    }
    return candidates.max { $0.rank < $1.rank }?.value
}

private func loadClaudeDesktopCredential(allowPrompt: Bool) throws -> ClaudeDesktopCredential {
    guard
        claudeDesktopHasCredentialMaterial(),
        let configData = try? Data(contentsOf: claudeDesktopConfigURL),
        let root = try? JSONSerialization.jsonObject(with: configData) as? [String: Any]
    else { throw ClaudeDesktopError.unavailable }
    let password = try safeStorageKey(service: "Claude Safe Storage", account: "Claude Key", allowPrompt: allowPrompt)
    let key = try claudeDesktopKey(from: password)
    guard let organization = claudeDesktopCookie("lastActiveOrg", key: key)?.lowercased(),
          UUID(uuidString: organization) != nil else {
        throw ClaudeDesktopError.noAccount
    }
    let v2 = decodedClaudeDesktopCache(root["oauth:tokenCacheV2"], key: key)
    let v1 = decodedClaudeDesktopCache(root["oauth:tokenCache"], key: key)
    guard
        var credential = bestClaudeDesktopCredential(in: v2, organization: organization)
            ?? bestClaudeDesktopCredential(in: v1, organization: organization)
    else { throw ClaudeDesktopError.noAccount }
    credential.organization = organization
    credential.sessionKey = claudeDesktopCookie("sessionKey", key: key)
    return credential
}

private final class ClaudeResetSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward the Desktop session cookie to a redirect.
    }
}

private let claudeResetSession = URLSession(configuration: .ephemeral, delegate: ClaudeResetSessionDelegate(), delegateQueue: nil)

private func claudeResetBank(from data: Data) -> [String: Any]? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let bank = root["cedar_ember"] as? [String: Any],
          let eligible = bank["eligible"] as? Bool,
          let grants = bank["grants"] as? [[String: Any]] else { return nil }
    // Only the count and expiry inputs leave the Mac's authenticated reader.
    return ["eligible": eligible, "grants": grants.map { grant in
        grant.filter { ["id", "resets_left", "resets_total", "ends_at", "paused"].contains($0.key) }
    }]
}

private func epoch(fromISO8601 value: Any?) -> Int? {
    guard let value = value as? String, !value.isEmpty else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    return date.map { Int($0.timeIntervalSince1970) }
}

private func claudeDesktopWindow(_ value: Any?) -> [String: Any] {
    guard
        let value = value as? [String: Any],
        let utilization = ((value["utilization"] ?? value["percent"]) as? NSNumber)?.doubleValue
    else { return ["used_percent": NSNull(), "resets_at": NSNull()] }
    return [
        "used_percent": max(0, min(100, Int(utilization))),
        "resets_at": epoch(fromISO8601: value["resets_at"]) ?? NSNull(),
    ]
}

private func claudePlanName(from root: [String: Any]) -> String? {
    let organization = root["organization"] as? [String: Any]
    let tier = (organization?["rate_limit_tier"] as? String)?.lowercased()
        ?? (root["rate_limit_tier"] as? String)?.lowercased()
    let stated = (organization?["subscription_type"] as? String)
        ?? (root["subscription_type"] as? String)
        ?? (organization?["organization_type"] as? String)
    let lower = stated?.lowercased() ?? tier
    guard let lower else { return nil }
    if lower.contains("ultra") || (lower.contains("max") && tier?.hasSuffix("_20x") == true) { return "Ultra" }
    let base = lower.contains("max") ? "Max"
        : lower.contains("team") ? "Team"
        : lower.contains("enterprise") ? "Enterprise"
        : lower.contains("pro") ? "Pro"
        : lower.contains("free") ? "Free"
        : lower.split(whereSeparator: { $0 == "_" || $0 == "-" })
            .map { $0.capitalized }.joined(separator: " ")
    return base
}

private func claudeDesktopQuotaSnapshot(from data: Data, plan: String? = nil) -> [String: Any]? {
    guard let source = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return nil
    }
    let fable = (source["limits"] as? [[String: Any]])?.first { limit in
        guard
            limit["kind"] as? String == "weekly_scoped",
            let scope = limit["scope"] as? [String: Any],
            let model = scope["model"] as? [String: Any],
            let name = model["display_name"] as? String
        else { return false }
        return name.caseInsensitiveCompare("Fable") == .orderedSame
    }
    var value: [String: Any] = [
        "updated_at": Int(Date().timeIntervalSince1970),
        "source": "claude-desktop",
        "five_hour": claudeDesktopWindow(source["five_hour"]),
        "weekly": claudeDesktopWindow(source["seven_day"]),
        "fable_weekly": claudeDesktopWindow(fable ?? source["seven_day_fable"]),
    ]
    if let plan = claudePlanName(from: source) ?? plan { value["plan"] = plan }
    let windows = ["five_hour", "weekly", "fable_weekly"]
    guard windows.contains(where: {
        (value[$0] as? [String: Any])?["used_percent"] is Int
    }) else { return nil }
    return value
}

private func installedBridgeURL(in launchAgent: Data?) -> URL? {
    guard
        let launchAgent,
        let plist = try? PropertyListSerialization.propertyList(from: launchAgent, format: nil) as? [String: Any],
        let arguments = plist["ProgramArguments"] as? [String],
        let path = arguments.first(where: { $0.hasPrefix("/") && $0.hasSuffix("/quota_bridge.py") })
    else { return nil }
    return URL(fileURLWithPath: path)
}

private func updateInstalledBridge(from source: URL?, to destination: URL) -> Bool {
    guard
        let source,
        let bundled = try? Data(contentsOf: source),
        (try? Data(contentsOf: destination)) != bundled
    else { return false }
    do {
        try bundled.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: destination.path
        )
        return true
    } catch {
        return false
    }
}

private struct QuotaWindow {
    let usedPercent: Int?
    let resetsAt: Int?

    var remainingPercent: Int? {
        usedPercent.map { max(0, min(100, 100 - $0)) }
    }
}

private struct ProviderQuotas {
    let status: String
    let plan: String?
    let fiveHour: QuotaWindow
    let weekly: QuotaWindow
    let fableWeekly: QuotaWindow
    let bankedResets: Int?
    let bankedResetExpirations: [Int]
    var authenticationRequired = false
    var credits: [String: Any]? = nil
    var apiCredits: [String: Any]? = nil
    var limits: [[String: Any]] = []
}

private func creditLines(_ provider: ProviderQuotas?, codex: Bool) -> [String] {
    let credits = codex ? (provider?.apiCredits?["currency"] as? String == "USD" ? provider?.apiCredits : nil) : provider?.credits
    func number(_ amount: Any?, dollars: Bool = true) -> String {
        guard let value = amount as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite, value.doubleValue >= 0 else { return "—" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: codex && !dollars ? "fr_CA" : "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = codex && !dollars
        formatter.minimumFractionDigits = codex && !dollars ? 0 : 2
        formatter.maximumFractionDigits = 2
        return (formatter.string(from: value) ?? "—") + (dollars ? "$" : "")
    }
    let stale = credits?["status"] as? String == "stale" ? "≈ " : ""
    var purchased = codex
        ? "CRÉDITS OPENAI : " + (provider?.credits?["unlimited"] as? Bool == true ? "ILLIMITÉS" : number(provider?.credits?["balance"], dollars: false))
        : "\(stale)API ACHETÉS : \(number(credits?["purchased"])) (USD)"
    if !codex, (credits?["promotional"] as? NSNumber)?.doubleValue ?? 0 > 0 { purchased += " · PROMO \(number(credits?["promotional"]))" }
    let granted = (credits?["monthly_granted"] as? NSNumber)?.doubleValue ?? 0
    let remaining = (credits?["monthly"] as? NSNumber)?.doubleValue
    var monthly = "\(stale)\(codex ? "API" : "MENSUEL RESTANT") : \(number(credits?["monthly"])) (USD)"
    if granted > 0 {
        let used = number(credits?["monthly"]) != "—" && number(credits?["monthly_granted"]) != "—"
            ? remaining.flatMap { $0 <= granted ? granted - $0 : nil } : nil
        monthly = "\(stale)\(codex ? "API" : "UTILISÉ") : \(number(used)) / \(number(credits?["monthly_granted"])) (USD)"
    }
    if let expiry = credits?["expires_at"] as? Int {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "dd/MM"
        monthly += " - exp. \(formatter.string(from: Date(timeIntervalSince1970: Double(expiry))))"
    } else if let day = credits?["expires_on"] as? String, day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
        monthly += " - exp. " + day.suffix(2) + "/" + day.dropFirst(5).prefix(2)
    }
    return [purchased, monthly]
}

private struct DisplaySleep: Codable, Equatable {
    var enabled = false
    var startMinute = 23 * 60
    var endMinute = 7 * 60
    var timezone = TimeZone.current.identifier

    enum CodingKeys: String, CodingKey {
        case enabled, timezone
        case startMinute = "start_minute", endMinute = "end_minute"
    }

    var valid: Bool {
        (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute)
            && startMinute != endMinute && TimeZone(identifier: timezone) != nil
    }

    static func read(_ value: Any?) -> DisplaySleep? {
        guard let value = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: value),
              let schedule = try? JSONDecoder().decode(Self.self, from: data),
              schedule.valid else { return nil }
        return schedule
    }
}

private func displaySleepResponseError(
    data: Data?, response: URLResponse?, error: Error?, expected: DisplaySleep? = nil
) -> String? {
    if let error {
        return (error as? URLError)?.code == .timedOut
            ? "La source met trop de temps à répondre. Vérifiez la connexion, puis réessayez."
            : "La connexion à la source a été interrompue. Vérifiez qu’elle est joignable, puis réessayez."
    }
    guard let status = (response as? HTTPURLResponse)?.statusCode else {
        return "La source n’a pas renvoyé de réponse HTTP valide."
    }
    switch status {
    case 200: break
    case 401, 403: return "La source a refusé l’accès. Vérifiez le jeton dans « Source des quotas… »."
    case 400, 422: return "La source a refusé l’horaire. Vérifiez les heures et le fuseau horaire."
    default: return "La source a renvoyé une erreur HTTP \(status). Réessayez dans quelques instants."
    }
    guard let data,
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let display = root["display"] as? [String: Any] else {
        return "La réponse de la source est incomplète. Réessayez dans quelques instants."
    }
    guard display.keys.contains("sleep") else {
        return "Mettez à jour le Companion source pour configurer la veille."
    }
    if let expected, DisplaySleep.read(display["sleep"]) != expected {
        return "La source n’a pas confirmé l’horaire demandé. Rouvrez les réglages pour vérifier l’horaire enregistré."
    }
    return nil
}

private final class DisplaySleepFields: NSStackView {
    let enabled = NSButton(checkboxWithTitle: "Activer la veille quotidienne", target: nil, action: nil)
    let start = NSDatePicker()
    let end = NSDatePicker()
    private let timezone: String

    init(schedule: DisplaySleep) {
        timezone = schedule.timezone
        super.init(frame: NSRect(x: 0, y: 0, width: 350, height: 145))
        orientation = .vertical
        alignment = .leading
        spacing = 12
        enabled.state = schedule.enabled ? .on : .off
        enabled.target = self
        enabled.action = #selector(updateEnabled)
        addArrangedSubview(enabled)
        let calendar = Calendar.current
        for (picker, minute, label) in [(start, schedule.startMinute, "Éteindre à"),
                                        (end, schedule.endMinute, "Rallumer à")] {
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .hourMinute
            picker.calendar = calendar
            picker.timeZone = calendar.timeZone
            picker.locale = Locale(identifier: "fr_CA")
            picker.dateValue = calendar.date(from: DateComponents(
                year: 2001, month: 1, day: 15, hour: minute / 60, minute: minute % 60
            ))!
            picker.setAccessibilityLabel(label)
        }
        let hours = NSGridView(views: [
            [NSTextField(labelWithString: "Éteindre à"), start],
            [NSTextField(labelWithString: "Rallumer à"), end],
        ])
        hours.rowSpacing = 8
        hours.heightAnchor.constraint(equalToConstant: 56).isActive = true
        addArrangedSubview(hours)
        let zone = NSTextField(labelWithString: "Fuseau horaire : \(timezone)")
        zone.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        zone.textColor = .secondaryLabelColor
        addArrangedSubview(zone)
        updateEnabled()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func updateEnabled() {
        start.isEnabled = enabled.state == .on
        end.isEnabled = enabled.state == .on
    }

    var schedule: DisplaySleep {
        let calendar = Calendar.current
        let minutes = [start, end].map {
            calendar.component(.hour, from: $0.dateValue) * 60
                + calendar.component(.minute, from: $0.dateValue)
        }
        return DisplaySleep(enabled: enabled.state == .on, startMinute: minutes[0],
                            endMinute: minutes[1], timezone: timezone)
    }
}

private func displaySleepIcon(screen: NSImage, brightness: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: 640, height: 196), flipped: true) { _ in
        NSColor(white: 0.35, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 640, height: 196), xRadius: 18, yRadius: 18).fill()
        NSColor(white: 0.08, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: 636, height: 192), xRadius: 16, yRadius: 16).fill()
        let lcd = NSRect(x: 10, y: 11, width: 620, height: 174)
        NSColor.black.setFill()
        lcd.fill()
        screen.draw(in: lcd, from: .zero, operation: .sourceOver, fraction: brightness,
                    respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        return true
    }
}

@MainActor
private final class DisplaySleepPanel: NSWindow, NSWindowDelegate {
    let fields: DisplaySleepFields
    private let preview = NSImageView()
    private let explanation = NSTextField(wrappingLabelWithString:
        "Tous les mini-écrans liés à cette source suivent cet horaire, même lorsque le Mac dort. Leur firmware doit prendre en charge la veille.")
    private var animation: Timer?

    init(schedule: DisplaySleep, snapshot: QuotaSnapshot?) {
        fields = DisplaySleepFields(schedule: schedule)
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 460),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Veille des mini-écrans"
        isReleasedWhenClosed = false
        delegate = self
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.setAccessibilityLabel("Aperçu du mini-écran qui s’éteint et se rallume")
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        explanation.font = .systemFont(ofSize: 13)
        explanation.textColor = .secondaryLabelColor
        let cancel = NSButton(title: "Annuler", target: self, action: #selector(cancelSchedule))
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: "Enregistrer", target: self, action: #selector(saveSchedule))
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, save])
        let stack = NSStackView(views: [preview, heading, explanation, fields, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: contentView!.bottomAnchor, constant: -20),
            preview.widthAnchor.constraint(equalTo: stack.widthAnchor),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 196 / 640),
            explanation.widthAnchor.constraint(equalTo: stack.widthAnchor),
            fields.widthAnchor.constraint(equalTo: stack.widthAnchor),
            fields.heightAnchor.constraint(equalToConstant: 112),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        let miniature = QuotaDashboardView(frame: NSRect(x: 0, y: 0, width: 640, height: 180))
        miniature.snapshot = snapshot
        if let bitmap = miniature.bitmapImageRepForCachingDisplay(in: miniature.bounds) {
            miniature.cacheDisplay(in: miniature.bounds, to: bitmap)
            let screen = NSImage(size: miniature.bounds.size)
            screen.addRepresentation(bitmap)
            preview.image = displaySleepIcon(screen: screen, brightness: 1)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let started = ProcessInfo.processInfo.systemUptime
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    let phase = (ProcessInfo.processInfo.systemUptime - started).truncatingRemainder(dividingBy: 6)
                    let brightness = phase < 3 ? min(1, 3 - phase) : max(0, phase - 5)
                    self?.preview.image = displaySleepIcon(screen: screen, brightness: CGFloat(brightness))
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                animation = timer
            }
        }
    }

    func run() -> DisplaySleep? {
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let result = NSApp.runModal(for: self)
        animation?.invalidate()
        orderOut(nil)
        return result == .OK ? fields.schedule : nil
    }

    @objc private func saveSchedule() {
        makeFirstResponder(nil)
        guard fields.schedule.valid else {
            explanation.stringValue = "Choisissez deux heures différentes pour éteindre et rallumer les écrans."
            return
        }
        NSApp.stopModal(withCode: .OK)
    }

    @objc private func cancelSchedule() { NSApp.stopModal(withCode: .cancel) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancelSchedule()
        return true
    }
}

private struct QuotaSnapshot {
    let codex: ProviderQuotas
    let claude: ProviderQuotas
    let refreshedAt: Int?
    let apiAddress: String
    let displayCodex: Bool?
    let displayClaude: Bool?
    let sleep: DisplaySleep?
    var gemini: ProviderQuotas? = nil
    var grok: ProviderQuotas? = nil
}

private func shellQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func bundledCodexExecutable(in app: URL) -> String? {
    ["Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"]
        .map { app.appendingPathComponent($0).path }
        .first(where: FileManager.default.isExecutableFile(atPath:))
}

private func executable(named name: String) -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var candidates = [
        "\(home)/.local/bin/\(name)",
        "/opt/homebrew/bin/\(name)",
        "/usr/local/bin/\(name)",
        "/usr/bin/\(name)",
    ]
    if name == "codex" {
        let apps = [
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex"),
            URL(fileURLWithPath: "/Applications/Codex.app"),
            URL(fileURLWithPath: "\(home)/Applications/Codex.app"),
        ].compactMap { $0 }
        candidates.insert(contentsOf: apps.compactMap(bundledCodexExecutable), at: 0)
    }
    if let direct = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) {
        return direct
    }
    let resolved = run("/bin/zsh", ["-lic", "command -v -- \(shellQuoted(name))"])
    return resolved.output.split(separator: "\n").reversed()
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        .first(where: FileManager.default.isExecutableFile(atPath:))
}

private func run(_ path: String?, _ arguments: [String]) -> CommandResult {
    guard let path else { return CommandResult(status: 127, output: "") }
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandResult(
            status: process.terminationStatus,
            output: String(decoding: data, as: UTF8.self)
        )
    } catch {
        return CommandResult(status: 126, output: error.localizedDescription)
    }
}

private func claudeState(from result: CommandResult) -> AuthState {
    guard
        result.status == 0,
        let data = result.output.data(using: .utf8),
        let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        value["loggedIn"] as? Bool == true,
        value["authMethod"] as? String == "claude.ai"
    else {
        return AuthState(connected: false, label: "connexion requise")
    }
    let plan = (value["subscriptionType"] as? String)?.capitalized ?? "abonnement"
    return AuthState(connected: true, label: "\(plan) connecté")
}

private func codexState(from result: CommandResult) -> AuthState {
    let connected = result.status == 0 && result.output.localizedCaseInsensitiveContains("ChatGPT")
    return AuthState(
        connected: connected,
        label: connected ? "ChatGPT connecté" : "connexion requise"
    )
}

private func autoLaunchEnabled(from result: CommandResult, label: String) -> Bool? {
    guard result.status == 0 else { return nil }
    return !result.output.contains("\"\(label)\" => disabled")
}

private func launchdPID(from output: String) -> pid_t? {
    for line in output.split(separator: "\n") {
        let fields = line.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
        if fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces) == "pid" {
            return Int32(fields[1].trimmingCharacters(in: .whitespaces))
        }
    }
    return nil
}

private func quotaWindow(_ value: Any?) -> QuotaWindow {
    let value = value as? [String: Any]
    return QuotaWindow(
        usedPercent: value?["used_percent"] as? Int,
        resetsAt: value?["resets_at"] as? Int
    )
}

private func providerQuotas(_ value: Any?) -> ProviderQuotas? {
    guard let value = value as? [String: Any] else { return nil }
    let resets = value["banked_resets"] as? [String: Any]
    return ProviderQuotas(
        status: value["status"] as? String ?? "error",
        plan: value["plan"] as? String,
        fiveHour: quotaWindow(value["five_hour"]),
        weekly: quotaWindow(value["weekly"]),
        fableWeekly: quotaWindow(value["fable_weekly"]),
        bankedResets: resets?["available_count"] as? Int,
        bankedResetExpirations: (resets?["expirations"] as? [[String: Any]] ?? [])
            .compactMap { $0["expires_at"] as? Int }.filter { $0 > 0 }.sorted(),
        authenticationRequired: value["error_reason"] as? String == "authentication_required",
        credits: value["credits"] as? [String: Any],
        apiCredits: value["api_credits"] as? [String: Any],
        limits: Array((value["limits"] as? [[String: Any]] ?? []).prefix(4))
    )
}

private func quotaSnapshot(from data: Data) -> QuotaSnapshot? {
    guard
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let providers = root["providers"] as? [String: Any],
        let codex = providerQuotas(providers["codex"]),
        let claude = providerQuotas(providers["claude"])
    else { return nil }
    let refresh = root["refresh"] as? [String: Any]
    let api = root["api"] as? [String: Any]
    let display = root["display"] as? [String: Any]
    return QuotaSnapshot(
        codex: codex,
        claude: claude,
        refreshedAt: refresh?["completed_at"] as? Int,
        apiAddress: api?["address"] as? String ?? "port 8788",
        displayCodex: display?["codex"] as? Bool,
        displayClaude: display?["claude"] as? Bool,
        sleep: DisplaySleep.read(display?["sleep"]),
        gemini: providerQuotas(providers["gemini"]), grok: providerQuotas(providers["grok"])
    )
}

private func remainingText(_ window: QuotaWindow) -> String {
    window.remainingPercent.map { "\($0)%" } ?? "—%"
}

private func compactRemainingText(_ window: QuotaWindow, percent: Bool) -> String {
    guard let remaining = window.remainingPercent else { return percent ? "—%" : "—" }
    return "\(remaining)\(percent ? "%" : "")"
}

private let showCodexPreference = "display.showCodex"
private let showClaudePreference = "display.showClaude"
private let showStatusIconsPreference = "display.showStatusIcons"
private let statusCodexPreference = "status.showCodex"
private let statusClaudePreference = "status.showClaude"
private let statusCodexLimitsPreference = "status.codexLimits"
private let statusClaudeLimitsPreference = "status.claudeLimits"
private let statusIconSize: CGFloat = 16

private enum StatusLimit: String, CaseIterable {
    case fiveHour, weekly, fableWeekly

    var title: String {
        switch self {
        case .fiveHour: return "Limite 5 h"
        case .weekly: return "Limite hebdomadaire"
        case .fableWeekly: return "Limite Fable uniquement"
        }
    }

    func window(in provider: ProviderQuotas?) -> QuotaWindow {
        let window: QuotaWindow?
        switch self {
        case .fiveHour: window = provider?.fiveHour
        case .weekly: window = provider?.weekly
        case .fableWeekly: window = provider?.fableWeekly
        }
        return window ?? QuotaWindow(usedPercent: nil, resetsAt: nil)
    }

    static func selected(_ values: [String]?, codex: Bool) -> [StatusLimit] {
        let selected = allCases.filter { (!codex || $0 != .fableWeekly) && (values ?? []).contains($0.rawValue) }
        return selected.isEmpty ? [.weekly] : selected
    }
}
private let persistentWindowPreference = "display.persistentWindow"
private let alwaysOnTopPreference = "display.alwaysOnTop"

private func expectedRemainingPercent(
    _ window: QuotaWindow,
    durationSeconds: Int,
    now: Int = Int(Date().timeIntervalSince1970)
) -> CGFloat? {
    guard let reset = window.resetsAt, durationSeconds > 0 else { return nil }
    return max(0, min(100, CGFloat(reset - now) / CGFloat(durationSeconds) * 100))
}

private func resetCountdown(
    _ window: QuotaWindow,
    now: Int = Int(Date().timeIntervalSince1970)
) -> String {
    guard let reset = window.resetsAt, reset > now else { return "—" }
    let seconds = reset - now
    let days = seconds / 86_400
    let hours = seconds % 86_400 / 3_600
    let minutes = seconds % 3_600 / 60
    if days > 0 { return "\(days)j \(hours)h" }
    if hours > 0 { return "\(hours)h \(minutes)m" }
    return "\(minutes)m"
}

private func bankedResetRows(_ provider: ProviderQuotas?, now: Int = Int(Date().timeIntervalSince1970)) -> [String] {
    guard let count = provider?.bankedResets else { return ["Resets en banque non disponibles"] }
    guard count > 0 else { return ["Aucun reset en banque"] }
    guard let expirations = provider?.bankedResetExpirations, !expirations.isEmpty else {
        return ["Dates d’expiration non fournies"]
    }
    return expirations.enumerated().map { index, expiry in
        let remaining = expiry > now
            ? "Dans \(resetCountdown(QuotaWindow(usedPercent: nil, resetsAt: expiry), now: now))"
            : "Expiré"
        return "#\(index + 1)   \(dateText(expiry))   ·   \(remaining)"
    }
}

private func statusProviderIcon(codex: Bool) -> NSImage? {
    let name = codex ? "CodexStatusIcon" : "ClaudeStatusIcon"
    guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
          let source = NSImage(contentsOf: url) else { return nil }
    // Exclude the transparent margin in the supplied Codex cutout.
    let sourceRect = codex ? NSRect(x: 24, y: 42, width: 1180, height: 1169)
        : NSRect(origin: .zero, size: source.size)
    return NSImage(size: NSSize(width: statusIconSize, height: statusIconSize), flipped: false) { rect in
        NSColor.labelColor.setFill()
        rect.fill()
        source.draw(in: rect, from: sourceRect, operation: .destinationIn, fraction: 1)
        return true
    }
}

@MainActor
private final class CompactStatusView: NSView {
    var snapshot: QuotaSnapshot?
    var bridgeOnline = false
    var codexConnected: Bool?
    var claudeConnected: Bool?
    var showCodex = true
    var showClaude = true
    var showIcons = true
    var codexLimits: [StatusLimit] = [.fiveHour, .weekly]
    var claudeLimits: [StatusLimit] = [.fiveHour, .weekly]
    private let codexIcon = statusProviderIcon(codex: true)
    private let claudeIcon = statusProviderIcon(codex: false)
    private var iconWidth: CGFloat { showIcons ? statusIconSize : 0 }
    private var textInset: CGFloat { showIcons ? statusIconSize + 2 : 0 }
    private var dividerInset: CGFloat { showIcons ? 6 : 0 }
    // Keep system-font feature dictionaries alive across AppKit's status-item snapshots.
    private let singleTextFont = NSFont.menuBarFont(ofSize: 0)
    private let stackedTextFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)
    private var textFont: NSFont { showCodex != showClaude ? singleTextFont : stackedTextFont }
    private var textHeight: CGFloat {
        showCodex != showClaude ? ceil(textFont.ascender - textFont.descender + textFont.leading) : 12
    }
    private var textAttributes: [NSAttributedString.Key: Any] {
        [.font: textFont,
         .foregroundColor: bridgeOnline ? NSColor.labelColor : NSColor.secondaryLabelColor]
    }

    private func displayedLimits(codex: Bool) -> [StatusLimit] {
        let provider = codex ? snapshot?.codex : snapshot?.claude
        let limits = (codex ? codexLimits : claudeLimits).filter {
            $0 != .fiveHour || provider?.fiveHour.remainingPercent != nil
        }
        return limits.isEmpty ? [.weekly] : limits
    }

    func percentageText(codex: Bool) -> String {
        let provider = codex ? snapshot?.codex : snapshot?.claude
        return displayedLimits(codex: codex)
            .map { compactRemainingText($0.window(in: provider), percent: false) }.joined(separator: "/") + "%"
    }

    var accessibilitySummary: String {
        [(true, showCodex), (false, showClaude)].filter { $0.1 }.map { codex, _ in
            let provider = codex ? snapshot?.codex : snapshot?.claude
            if provider?.authenticationRequired == true {
                return "\(codex ? "Codex" : "Claude") — connexion requise"
            }
            let limits = displayedLimits(codex: codex).map {
                "\($0.title) : \(remainingText($0.window(in: provider))) restants"
            }.joined(separator: ", ")
            return "\(codex ? "Codex" : "Claude") — \(limits)"
        }.joined(separator: "\n")
    }

    var contentWidth: CGFloat {
        let widths = [(true, showCodex), (false, showClaude)].filter { $0.1 }.map {
            (percentageText(codex: $0.0) as NSString).size(withAttributes: textAttributes).width
        }
        return ceil(widths.max() ?? 0) + (showCodex && showClaude ? 2 * textInset + dividerInset : textInset)
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if showCodex != showClaude {
            drawProviderIcon(codex: showCodex, x: 0)
            drawPercentage(codex: showCodex, x: textInset, y: (bounds.height - textHeight) / 2,
                           width: bounds.width - textInset, alignment: .left)
            return
        }
        drawProviderIcon(codex: false, x: 0)
        drawProviderIcon(codex: true, x: bounds.width - iconWidth)
        drawDivider()
        let textWidth = bounds.width - 2 * textInset - dividerInset
        drawPercentage(codex: true, x: textInset + dividerInset, y: 0, width: textWidth, alignment: .right)
        drawPercentage(codex: false, x: textInset, y: 10, width: textWidth, alignment: .left)
    }

    private func drawPercentage(codex: Bool, x: CGFloat, y: CGFloat, width: CGFloat, alignment: NSTextAlignment) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        var attributes = textAttributes
        attributes[.paragraphStyle] = paragraph
        (percentageText(codex: codex) as NSString).draw(
            in: NSRect(x: x, y: y, width: width, height: textHeight), withAttributes: attributes
        )
    }

    private func drawProviderIcon(codex: Bool, x: CGFloat) {
        guard showIcons else { return }
        let connected = codex ? codexConnected : claudeConnected
        (codex ? codexIcon : claudeIcon)?.draw(
            in: NSRect(x: x, y: (bounds.height - iconWidth) / 2, width: iconWidth, height: iconWidth),
            from: .zero, operation: .sourceOver, fraction: connected == false ? 0.45 : 1
        )
    }

    private func drawDivider() {
        let divider = NSBezierPath()
        if showIcons {
            divider.move(to: NSPoint(x: textInset, y: 4.5))
            divider.line(to: NSPoint(x: textInset + dividerInset, y: 10.5))
            divider.line(to: NSPoint(x: bounds.width - textInset - dividerInset, y: 10.5))
            divider.line(to: NSPoint(x: bounds.width - textInset, y: 17.5))
        } else {
            divider.move(to: NSPoint(x: 0, y: 10.5))
            divider.line(to: NSPoint(x: bounds.width, y: 10.5))
        }
        divider.lineWidth = 1.25
        divider.lineCapStyle = .round
        NSColor.labelColor.withAlphaComponent(0.78).setStroke()
        divider.stroke()
    }
}

private func dateText(_ timestamp: Int?, timeOnly: Bool = false) -> String {
    guard let timestamp else { return "—" }
    let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "fr_CA")
    if timeOnly && Calendar.current.isDateInToday(date) {
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    return formatter.string(from: date)
}

private func bridgeBaseURL(from value: String?) -> URL? {
    let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let candidate = value.isEmpty ? "http://127.0.0.1:8788" : value.contains("://") ? value : "http://\(value)"
    guard
        let components = URLComponents(string: candidate),
        ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
        components.host != nil,
        components.user == nil,
        components.password == nil,
        components.query == nil,
        components.fragment == nil,
        components.path.isEmpty || components.path == "/"
    else { return nil }
    return components.url
}

private func isLocalBridge(_ url: URL) -> Bool {
    url.host == "127.0.0.1" || url.host == "localhost" || url.host == "::1"
}

private func apiToken(_ value: String) -> String? {
    let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return (16...256).contains(token.utf8.count)
        && token.unicodeScalars.allSatisfy { (33...126).contains($0.value) } ? token : nil
}

// Adafruit GFX classic glyphs used by the mini-screen firmware (row 8 includes descenders).
private let miniScreenGlyphs: [Character: [UInt8]] = [
    " ": [0x00, 0x00, 0x00, 0x00, 0x00],
    "%": [0x23, 0x13, 0x08, 0x64, 0x62],
    "-": [0x08, 0x08, 0x08, 0x08, 0x08],
    "—": [0x08, 0x08, 0x08, 0x08, 0x08],
    ".": [0x00, 0x00, 0x60, 0x60, 0x00],
    ":": [0x00, 0x00, 0x14, 0x00, 0x00],
    "?": [0x02, 0x01, 0x59, 0x09, 0x06],
    "[": [0x00, 0x7F, 0x41, 0x41, 0x41],
    "]": [0x00, 0x41, 0x41, 0x41, 0x7F],
    "_": [0x40, 0x40, 0x40, 0x40, 0x40],
    "0": [0x3E, 0x51, 0x49, 0x45, 0x3E],
    "1": [0x00, 0x42, 0x7F, 0x40, 0x00],
    "2": [0x72, 0x49, 0x49, 0x49, 0x46],
    "3": [0x21, 0x41, 0x49, 0x4D, 0x33],
    "4": [0x18, 0x14, 0x12, 0x7F, 0x10],
    "5": [0x27, 0x45, 0x45, 0x45, 0x39],
    "6": [0x3C, 0x4A, 0x49, 0x49, 0x31],
    "7": [0x41, 0x21, 0x11, 0x09, 0x07],
    "8": [0x36, 0x49, 0x49, 0x49, 0x36],
    "9": [0x46, 0x49, 0x49, 0x29, 0x1E],
    "A": [0x7C, 0x12, 0x11, 0x12, 0x7C],
    "B": [0x7F, 0x49, 0x49, 0x49, 0x36],
    "C": [0x3E, 0x41, 0x41, 0x41, 0x22],
    "D": [0x7F, 0x41, 0x41, 0x41, 0x3E],
    "E": [0x7F, 0x49, 0x49, 0x49, 0x41],
    "F": [0x7F, 0x09, 0x09, 0x09, 0x01],
    "G": [0x3E, 0x41, 0x41, 0x51, 0x73],
    "H": [0x7F, 0x08, 0x08, 0x08, 0x7F],
    "I": [0x00, 0x41, 0x7F, 0x41, 0x00],
    "J": [0x20, 0x40, 0x41, 0x3F, 0x01],
    "K": [0x7F, 0x08, 0x14, 0x22, 0x41],
    "L": [0x7F, 0x40, 0x40, 0x40, 0x40],
    "M": [0x7F, 0x02, 0x1C, 0x02, 0x7F],
    "N": [0x7F, 0x04, 0x08, 0x10, 0x7F],
    "O": [0x3E, 0x41, 0x41, 0x41, 0x3E],
    "P": [0x7F, 0x09, 0x09, 0x09, 0x06],
    "Q": [0x3E, 0x41, 0x51, 0x21, 0x5E],
    "R": [0x7F, 0x09, 0x19, 0x29, 0x46],
    "S": [0x26, 0x49, 0x49, 0x49, 0x32],
    "T": [0x03, 0x01, 0x7F, 0x01, 0x03],
    "U": [0x3F, 0x40, 0x40, 0x40, 0x3F],
    "V": [0x1F, 0x20, 0x40, 0x20, 0x1F],
    "W": [0x3F, 0x40, 0x38, 0x40, 0x3F],
    "X": [0x63, 0x14, 0x08, 0x14, 0x63],
    "Y": [0x03, 0x04, 0x78, 0x04, 0x03],
    "Z": [0x61, 0x59, 0x49, 0x4D, 0x43],
    "a": [0x20, 0x54, 0x54, 0x78, 0x40],
    "b": [0x7F, 0x28, 0x44, 0x44, 0x38],
    "c": [0x38, 0x44, 0x44, 0x44, 0x28],
    "d": [0x38, 0x44, 0x44, 0x28, 0x7F],
    "e": [0x38, 0x54, 0x54, 0x54, 0x18],
    "è": [0x39, 0x55, 0x54, 0x54, 0x58],
    "f": [0x00, 0x08, 0x7E, 0x09, 0x02],
    "g": [0x18, 0xA4, 0xA4, 0x9C, 0x78],
    "h": [0x7F, 0x08, 0x04, 0x04, 0x78],
    "i": [0x00, 0x44, 0x7D, 0x40, 0x00],
    "j": [0x20, 0x40, 0x40, 0x3D, 0x00],
    "k": [0x7F, 0x10, 0x28, 0x44, 0x00],
    "l": [0x00, 0x41, 0x7F, 0x40, 0x00],
    "m": [0x7C, 0x04, 0x78, 0x04, 0x78],
    "n": [0x7C, 0x08, 0x04, 0x04, 0x78],
    "o": [0x38, 0x44, 0x44, 0x44, 0x38],
    "p": [0xFC, 0x18, 0x24, 0x24, 0x18],
    "q": [0x18, 0x24, 0x24, 0x18, 0xFC],
    "r": [0x7C, 0x08, 0x04, 0x04, 0x08],
    "s": [0x48, 0x54, 0x54, 0x54, 0x24],
    "t": [0x04, 0x04, 0x3F, 0x44, 0x24],
    "u": [0x3C, 0x40, 0x40, 0x20, 0x7C],
    "v": [0x1C, 0x20, 0x40, 0x20, 0x1C],
    "w": [0x3C, 0x40, 0x30, 0x40, 0x3C],
    "x": [0x44, 0x28, 0x10, 0x28, 0x44],
    "y": [0x4C, 0x90, 0x90, 0x90, 0x7C],
    "z": [0x44, 0x64, 0x54, 0x4C, 0x44],
]

// Same geometry and two-frame motion as drawCodexLogo/drawClaudeMascot in the firmware.
private func miniScreenProviderIcon(codex: Bool, frame: Int, color: NSColor, background: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 32, height: 26), flipped: true) { _ in
        let x: CGFloat = 16, y: CGFloat = 13
        let bob = CGFloat(frame & 1)
        color.setFill()
        if codex {
            let radius = 4 + bob
            let petals: [(CGFloat, CGFloat)] = [(0, -6), (5, -3), (5, 3), (0, 6), (-5, 3), (-5, -3)]
            for (dx, dy) in petals {
                NSBezierPath(ovalIn: NSRect(x: x + dx - radius, y: y + dy - radius, width: radius * 2, height: radius * 2)).fill()
            }
            NSBezierPath(ovalIn: NSRect(x: x - radius - 1, y: y - radius - 1, width: (radius + 1) * 2, height: (radius + 1) * 2)).fill()
            background.setStroke()
            let chevron = NSBezierPath()
            chevron.move(to: NSPoint(x: x - 5, y: y - 4))
            chevron.line(to: NSPoint(x: x - 2, y: y))
            chevron.line(to: NSPoint(x: x - 5, y: y + 4))
            chevron.stroke()
            background.setFill()
            NSRect(x: x + 1, y: y + 4, width: 6, height: 1).fill()
        } else {
            let top = y - 8 - bob
            NSRect(x: x - 10, y: top, width: 20, height: 13).fill()
            NSRect(x: x - 15, y: top + 5, width: 5, height: 5).fill()
            NSRect(x: x + 10, y: top + 5, width: 5, height: 5).fill()
            for (dx, height): (CGFloat, CGFloat) in [(-9, 6 - bob), (-4, 5 + bob), (3, 5 + bob), (8, 6 - bob)] {
                NSRect(x: x + dx, y: top + 13, width: 3, height: height).fill()
            }
            background.setFill()
            NSRect(x: x - 6, y: top + 3, width: 3, height: 3).fill()
            NSRect(x: x + 4, y: top + 3, width: 3, height: 3).fill()
        }
        return true
    }
}

private func dashboardPanelRects(
    in screen: NSRect,
    showCodex requestedCodex: Bool,
    showClaude requestedClaude: Bool
) -> (codex: NSRect?, claude: NSRect?) {
    let showCodex = requestedCodex || !requestedClaude
    let showClaude = requestedClaude || !requestedCodex
    let both = showCodex && showClaude
    let gap: CGFloat = 8
    let width = both ? (screen.width - 24) / 2 : screen.width - 16
    let firstX = screen.minX + 8
    return (
        showCodex ? NSRect(x: firstX, y: screen.minY + 8, width: width, height: 158) : nil,
        showClaude ? NSRect(x: both ? firstX + width + gap : firstX, y: screen.minY + 8, width: width, height: 158) : nil
    )
}

private func dashboardQuotaRects(
    in rect: NSRect,
    fiveHour: QuotaWindow
) -> (fiveHour: NSRect?, weekly: NSRect) {
    let hasFiveHour = fiveHour.remainingPercent != nil
    let width = hasFiveHour ? (rect.width - 28) / 2 : rect.width - 20
    let first = NSRect(x: rect.minX + 10, y: rect.minY + 38, width: width, height: 78)
    return (
        hasFiveHour ? first : nil,
        first.offsetBy(dx: hasFiveHour ? width + 8 : 0, dy: 0)
    )
}

@MainActor
private final class QuotaDashboardView: NSView {
    private let screenColor = NSColor(srgbRed: 7 / 255, green: 10 / 255, blue: 18 / 255, alpha: 1)
    private let cellColor = NSColor(srgbRed: 19 / 255, green: 27 / 255, blue: 43 / 255, alpha: 1)
    private let trackColor = NSColor(srgbRed: 35 / 255, green: 46 / 255, blue: 66 / 255, alpha: 1)
    private let textColor = NSColor(srgbRed: 230 / 255, green: 237 / 255, blue: 245 / 255, alpha: 1)
    private let mutedColor = NSColor(srgbRed: 124 / 255, green: 141 / 255, blue: 164 / 255, alpha: 1)
    private let codexColor = NSColor(srgbRed: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1)
    private let claudeColor = NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)
    private let greenColor = NSColor(srgbRed: 52 / 255, green: 211 / 255, blue: 153 / 255, alpha: 1)
    private let amberColor = NSColor(srgbRed: 251 / 255, green: 191 / 255, blue: 36 / 255, alpha: 1)
    private let redColor = NSColor(srgbRed: 248 / 255, green: 113 / 255, blue: 113 / 255, alpha: 1)
    private let refreshSpinner = NSProgressIndicator()
    private var iconFrame = 0
    let refreshButton = NSButton()
    let bankedResetsButton = NSButton()
    let claudeResetsButton = NSButton()
    let quotaPageButton = NSButton()
    private(set) var quotaPage = 0
    private let bankedResetsScroll = NSScrollView()
    private let bankedResetsText = NSTextField(labelWithString: "")
    private(set) var bankedResetProvider: String? = nil
    var showingBankedResets: Bool { bankedResetProvider != nil }
    private var resetProviderQuotas: ProviderQuotas? {
        bankedResetProvider == "claude" ? snapshot?.claude : snapshot?.codex
    }

    var apiOnline = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(accessibilitySummary)
        }
    }
    var snapshot: QuotaSnapshot? {
        didSet {
            updateBankedResets()
            needsDisplay = true
            setAccessibilityValue(accessibilitySummary)
        }
    }
    var showCodex = true {
        didSet {
            updateBankedResets()
            needsDisplay = true
            setAccessibilityValue(accessibilitySummary)
        }
    }
    var showClaude = true {
        didSet {
            updateBankedResets()
            needsDisplay = true
            setAccessibilityValue(accessibilitySummary)
        }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Quotas Codex et Claude")
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        refreshButton.imagePosition = .imageOnly
        refreshButton.imageScaling = .scaleProportionallyDown
        refreshButton.isBordered = false
        refreshButton.contentTintColor = mutedColor
        refreshButton.toolTip = "Actualiser les quotas"
        refreshButton.setAccessibilityLabel("Actualiser les quotas")
        refreshButton.frame = NSRect(x: frameRect.width - 43, y: 183, width: 20, height: 20)
        refreshButton.autoresizingMask = [.minXMargin]
        addSubview(refreshButton)
        refreshSpinner.style = .spinning
        refreshSpinner.controlSize = .small
        refreshSpinner.isIndeterminate = true
        refreshSpinner.isDisplayedWhenStopped = false
        refreshSpinner.isHidden = true
        refreshSpinner.frame = NSRect(x: frameRect.width - 40, y: 186, width: 14, height: 14)
        refreshSpinner.autoresizingMask = [.minXMargin]
        refreshSpinner.setAccessibilityLabel("Actualisation des quotas en cours")
        addSubview(refreshSpinner)
        for (index, button) in [bankedResetsButton, claudeResetsButton].enumerated() {
            button.title = ""
            button.isBordered = false
            button.target = self
            button.action = #selector(toggleBankedResets(_:))
            button.tag = index
        }
        bankedResetsScroll.drawsBackground = false
        bankedResetsScroll.hasVerticalScroller = true
        bankedResetsScroll.autohidesScrollers = true
        bankedResetsScroll.documentView = bankedResetsText
        addSubview(bankedResetsScroll)
        addSubview(bankedResetsButton)
        addSubview(claudeResetsButton)
        quotaPageButton.frame = NSRect(x: 20, y: 181, width: 72, height: 26)
        quotaPageButton.isBordered = false
        quotaPageButton.contentTintColor = textColor
        quotaPageButton.target = self
        quotaPageButton.action = #selector(changeQuotaPage)
        addSubview(quotaPageButton)
        updateBankedResets()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        return showingBankedResets && NSApp?.currentEvent?.type == .scrollWheel
            ? bankedResetsScroll : target
    }

    @objc private func toggleBankedResets(_ sender: NSButton) {
        bankedResetProvider = showingBankedResets ? nil : sender.tag == 1 ? "claude" : "codex"
        updateBankedResets()
        needsDisplay = true
        setAccessibilityValue(accessibilitySummary)
    }

    @objc private func changeQuotaPage() {
        quotaPage = 1 - quotaPage
        bankedResetProvider = nil
        updateBankedResets()
        needsDisplay = true
        setAccessibilityValue(accessibilitySummary)
    }

    private func updateBankedResets() {
        quotaPageButton.title = quotaPage == 0 ? "1 / 2  ›" : "‹  2 / 2"
        quotaPageButton.setAccessibilityLabel(quotaPage == 0 ? "Afficher Gemini et Grok" : "Afficher Codex et Claude")
        let screen = bounds.insetBy(dx: 8, dy: 6)
        let panels = dashboardPanelRects(in: screen, showCodex: showCodex, showClaude: showClaude)
        if bankedResetProvider == "codex" && panels.codex == nil || bankedResetProvider == "claude" && panels.claude == nil {
            bankedResetProvider = nil
        }
        let full = dashboardPanelRects(in: screen, showCodex: true, showClaude: false).codex!
        bankedResetsButton.isHidden = quotaPage == 1 || (!showingBankedResets && panels.codex == nil)
        bankedResetsButton.frame = showingBankedResets ? bounds : panels.codex ?? .zero
        let label = showingBankedResets ? "Cliquer n’importe où pour revenir aux quotas" : "Codex : voir les dates d’expiration des resets en banque"
        bankedResetsButton.toolTip = label + "\n" + creditLines(snapshot?.codex, codex: true).joined(separator: "\n")
            + "\nCrédits API mensuels : montant utilisé / accordé; expiration en UTC."
            + ((snapshot?.codex.apiCredits?["organization_id"] as? String).map { "\nOrganisation OpenAI : \($0)" } ?? "")
            + (snapshot?.codex.apiCredits?["status"] as? String == "stale" ? "\nCrédits non actualisés : reconnectez OpenAI Platform sur le Mac source." : "")
        bankedResetsButton.setAccessibilityLabel(bankedResetsButton.toolTip)
        bankedResetsButton.keyEquivalent = showingBankedResets ? "\u{1b}" : ""
        claudeResetsButton.isHidden = quotaPage == 1 || showingBankedResets || panels.claude == nil
        claudeResetsButton.frame = panels.claude ?? .zero
        claudeResetsButton.toolTip = "Claude : voir les dates d’expiration des resets en banque\n" + creditLines(snapshot?.claude, codex: false).joined(separator: "\n")
            + "\nCrédits API mensuels : montant utilisé / accordé; expiration en UTC."
            + ((snapshot?.claude.credits?["organization_id"] as? String).map { "\nOrganisation Console : \($0)" } ?? "")
            + (snapshot?.claude.credits?["status"] as? String == "stale" ? "\nCrédits non actualisés : reconnectez Claude Console." : "")
        claudeResetsButton.setAccessibilityLabel(claudeResetsButton.toolTip)
        bankedResetsScroll.isHidden = !showingBankedResets
        guard showingBankedResets else { return }
        bankedResetsScroll.frame = NSRect(x: full.minX + 146, y: full.minY + 48, width: full.width - 158, height: 100)
        let rows = bankedResetRows(resetProviderQuotas)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 25
        style.maximumLineHeight = 25
        bankedResetsText.attributedStringValue = NSAttributedString(string: rows.joined(separator: "\n"), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: textColor, .paragraphStyle: style,
        ])
        bankedResetsText.frame = NSRect(x: 0, y: 0, width: bankedResetsScroll.contentSize.width, height: CGFloat(rows.count) * 25)
    }

    func setRefreshing(_ active: Bool) {
        refreshButton.isHidden = active
        // Older AppKit versions let a stopped indicator intercept the button underneath.
        refreshSpinner.isHidden = !active
        active ? refreshSpinner.startAnimation(nil) : refreshSpinner.stopAnimation(nil)
    }

    func animateProviderIcons() {
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        iconFrame ^= 1
        let panels = dashboardPanelRects(in: bounds.insetBy(dx: 8, dy: 6), showCodex: showCodex, showClaude: showClaude)
        for rect in [panels.codex, panels.claude].compactMap({ $0 }) {
            setNeedsDisplay(NSRect(x: rect.minX + 6, y: rect.minY + 8, width: 32, height: 26))
        }
    }

    private var accessibilitySummary: String {
        guard let snapshot else { return "Chargement des quotas" }
        if quotaPage == 1 {
            return "Page 2 sur 2. Gemini, forfait \(snapshot.gemini?.plan ?? "inconnu"), 5 heures \(snapshot.gemini.map { remainingText($0.fiveHour) } ?? "—"), semaine \(snapshot.gemini.map { remainingText($0.weekly) } ?? "—"). Grok, forfait \(snapshot.grok?.plan ?? "inconnu"). " + (snapshot.grok?.limits ?? []).map { "\($0["label"] as? String ?? "Quota") : \($0["remaining"] as? Int ?? 0) sur \($0["total"] as? Int ?? 0) restants." }.joined(separator: " ")
        }
        var parts: [String] = []
        if showingBankedResets {
            parts.append("\(bankedResetProvider == "claude" ? "Claude" : "Codex"), \(resetProviderQuotas?.bankedResets.map(String.init) ?? "—") resets en banque. " + bankedResetRows(resetProviderQuotas).joined(separator: ". "))
        } else if showCodex {
            parts.append(creditLines(snapshot.codex, codex: true).joined(separator: ". "))
            parts.append("Crédits API mensuels : montant utilisé / accordé; expiration en UTC.")
            if snapshot.codex.apiCredits?["status"] as? String == "stale" { parts.append("Crédits non actualisés : reconnectez OpenAI Platform sur le Mac source.") }
            let fiveHour = snapshot.codex.fiveHour.remainingPercent == nil ? "" : ", 5 heures \(remainingText(snapshot.codex.fiveHour))"
            parts.append("Codex, forfait \(snapshot.codex.plan ?? "inconnu")\(fiveHour), semaine \(remainingText(snapshot.codex.weekly)).")
        }
        if showClaude && !showingBankedResets {
            parts.append("Crédits API mensuels : montant utilisé / accordé; expiration en UTC.")
            parts.append(creditLines(snapshot.claude, codex: false).joined(separator: ". "))
            let fiveHour = snapshot.claude.fiveHour.remainingPercent == nil ? "" : ", 5 heures \(remainingText(snapshot.claude.fiveHour))"
            parts.append("Claude, forfait \(snapshot.claude.plan ?? "inconnu")\(fiveHour), semaine \(remainingText(snapshot.claude.weekly)), Fable \(remainingText(snapshot.claude.fableWeekly)), \(snapshot.claude.bankedResets.map(String.init) ?? "—") resets en banque.")
        }
        if showClaude && snapshot.claude.authenticationRequired { parts.append("Claude : connexion requise.") }
        parts.append("API \(snapshot.apiAddress), \(apiOnline ? "en ligne" : "hors ligne"). Dernière actualisation \(dateText(snapshot.refreshedAt, timeOnly: true)).")
        return parts.joined(separator: " ")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let screen = bounds.insetBy(dx: 8, dy: 6)
        screenColor.setFill()
        NSBezierPath(roundedRect: screen, xRadius: 12, yRadius: 12).fill()

        let empty = ProviderQuotas(
            status: "loading",
            plan: nil,
            fiveHour: QuotaWindow(usedPercent: nil, resetsAt: nil),
            weekly: QuotaWindow(usedPercent: nil, resetsAt: nil),
            fableWeekly: QuotaWindow(usedPercent: nil, resetsAt: nil),
            bankedResets: nil,
            bankedResetExpirations: []
        )
        let panels = dashboardPanelRects(in: screen, showCodex: quotaPage == 1 || showingBankedResets || showCodex, showClaude: quotaPage == 1 || (!showingBankedResets && showClaude))
        if quotaPage == 1 {
            for (title, provider, rect, accent, panelColor) in [
                ("GEMINI", snapshot?.gemini, panels.codex!, NSColor(srgbRed: 167/255, green: 139/255, blue: 250/255, alpha: 1), NSColor(srgbRed: 28/255, green: 22/255, blue: 49/255, alpha: 1)),
                ("GROK", snapshot?.grok, panels.claude!, NSColor(srgbRed: 209/255, green: 213/255, blue: 219/255, alpha: 1), NSColor(srgbRed: 25/255, green: 33/255, blue: 44/255, alpha: 1))
            ] {
                drawProviderCard(title: title, provider: provider ?? empty, rect: rect, panelColor: panelColor,
                                 accent: accent, codex: false, compactLabel: "", compactWindow: nil, compactCount: nil)
            }
        } else if showingBankedResets, let rect = panels.codex {
            drawBankedResets(in: rect)
        } else if let rect = panels.codex {
            drawProviderCard(
                title: "CODEX",
                provider: snapshot?.codex ?? empty,
                rect: rect,
                panelColor: NSColor(srgbRed: 8 / 255, green: 29 / 255, blue: 48 / 255, alpha: 1),
                accent: codexColor,
                codex: true,
                compactLabel: "RESETS:",
                compactWindow: nil,
                compactCount: snapshot?.codex.bankedResets
            )
        }
        if quotaPage == 0, let rect = panels.claude {
            drawProviderCard(
                title: "CLAUDE",
                provider: snapshot?.claude ?? empty,
                rect: rect,
                panelColor: NSColor(srgbRed: 43 / 255, green: 24 / 255, blue: 21 / 255, alpha: 1),
                accent: claudeColor,
                codex: false,
                compactLabel: "FABLE:",
                compactWindow: snapshot?.claude.fableWeekly,
                compactCount: nil
            )
        }
        trackColor.setFill()
        NSRect(x: screen.minX + 12, y: 180, width: screen.width - 24, height: 1).fill()
        drawMiniScreenText(
            "Dernière actualisation : \(dateText(snapshot?.refreshedAt, timeOnly: true))",
            in: NSRect(x: screen.minX + 12, y: 187, width: screen.width - 55, height: 12),
            scale: 1.5,
            color: mutedColor,
            alignment: .right
        )
        trackColor.setFill()
        NSRect(x: screen.minX + 12, y: 208, width: screen.width - 24, height: 1).fill()
        drawAPIStatus(y: 219)
    }

    private func drawBankedResets(in rect: NSRect) {
        let codex = bankedResetProvider != "claude"
        let accent = codex ? codexColor : claudeColor
        (codex ? NSColor(srgbRed: 8 / 255, green: 29 / 255, blue: 48 / 255, alpha: 1)
               : NSColor(srgbRed: 43 / 255, green: 24 / 255, blue: 21 / 255, alpha: 1)).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 4), xRadius: 2, yRadius: 2).fill()
        miniScreenProviderIcon(codex: codex, frame: iconFrame, color: accent, background: screenColor).draw(
            in: NSRect(x: rect.minX + 6, y: rect.minY + 8, width: 32, height: 26),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
        )
        drawMiniScreenText("RESETS EN BANQUE", in: NSRect(x: rect.minX + 44, y: rect.minY + 12, width: 250, height: 14), scale: 2, color: textColor)
        drawText("Cliquer pour revenir", in: NSRect(x: rect.maxX - 130, y: rect.minY + 12, width: 116, height: 16), font: .systemFont(ofSize: 11, weight: .medium), color: accent, alignment: .right)
        drawMiniScreenText(resetProviderQuotas?.bankedResets.map(String.init) ?? "—", in: NSRect(x: rect.minX + 24, y: rect.minY + 58, width: 98, height: 35), scale: 5, color: accent, alignment: .center)
        drawText("DISPONIBLES", in: NSRect(x: rect.minX + 14, y: rect.minY + 111, width: 118, height: 12), font: .systemFont(ofSize: 9, weight: .bold), color: mutedColor, alignment: .center)
    }

    private func drawProviderCard(
        title: String,
        provider: ProviderQuotas,
        rect: NSRect,
        panelColor: NSColor,
        accent: NSColor,
        codex: Bool,
        compactLabel: String,
        compactWindow: QuotaWindow?,
        compactCount: Int?
    ) {
        panelColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        accent.setFill()
        NSBezierPath(
            roundedRect: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 4),
            xRadius: 2,
            yRadius: 2
        ).fill()

        if title == "GEMINI" || title == "GROK" {
            drawText(title == "GEMINI" ? "✦" : "𝕏", in: NSRect(x: rect.minX + 8, y: rect.minY + 5, width: 28, height: 28), font: .systemFont(ofSize: 25), color: accent, alignment: .center)
        } else { miniScreenProviderIcon(codex: codex, frame: iconFrame, color: accent, background: screenColor).draw(
            in: NSRect(x: rect.minX + 6, y: rect.minY + 8, width: 32, height: 26),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
        ) }
        drawMiniScreenText(
            title,
            in: NSRect(x: rect.minX + 44, y: rect.minY + 12, width: CGFloat(title.count * 12), height: 14),
            scale: 2,
            color: textColor
        )
        let plan = provider.authenticationRequired ? "À CONNECTER" : provider.plan?.uppercased() ?? "—"
        let planFont = NSFont.systemFont(ofSize: 9, weight: .bold)
        let planX = rect.minX + 52 + CGFloat(title.count * 12)
        let planWidth = ceil((plan as NSString).size(withAttributes: [.font: planFont]).width) + 12
        let planRect = NSRect(x: planX, y: rect.minY + 11, width: min(planWidth, rect.maxX - 26 - planX), height: 18)
        cellColor.setFill()
        NSBezierPath(roundedRect: planRect, xRadius: 9, yRadius: 9).fill()
        drawText(
            plan,
            in: planRect.insetBy(dx: 5, dy: 3),
            font: planFont,
            color: accent,
            alignment: .center
        )

        statusColor(provider.status).setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.maxX - 17, y: rect.minY + 17, width: 7, height: 7)).fill()

        if title == "GROK" {
            for (index, limit) in provider.limits.enumerated() {
                let y = rect.minY + 39 + CGFloat(index * 27)
                let hours = (limit["duration_seconds"] as? Int ?? 0) / 3600
                drawText("\(limit["label"] as? String ?? "—") · \(hours) h", in: NSRect(x: rect.minX + 10, y: y, width: 148, height: 12), font: .systemFont(ofSize: 9, weight: .bold), color: mutedColor)
                drawText("\(limit["remaining"] as? Int ?? 0) / \(limit["total"] as? Int ?? 0) restants", in: NSRect(x: rect.minX + 152, y: y, width: rect.width - 162, height: 12), font: .monospacedDigitSystemFont(ofSize: 9, weight: .medium), color: accent, alignment: .right)
                drawBar(in: NSRect(x: rect.minX + 10, y: y + 15, width: rect.width - 20, height: 5), percent: quotaWindow(limit).remainingPercent, accent: accent)
            }
            if provider.limits.isEmpty { drawText("Connecter Grok dans les paramètres", in: NSRect(x: rect.minX + 10, y: rect.minY + 75, width: rect.width - 20, height: 20), font: .systemFont(ofSize: 12), color: mutedColor, alignment: .center) }
            return
        }

        let cells = dashboardQuotaRects(in: rect, fiveHour: provider.fiveHour)
        if let fiveHourRect = cells.fiveHour {
            drawQuotaCell(
                label: "5 HEURES",
                window: provider.fiveHour,
                rect: fiveHourRect,
                accent: accent,
                durationSeconds: 5 * 3_600,
                segmentCount: 5
            )
        }
        drawQuotaCell(
            label: "SEMAINE",
            window: provider.weekly,
            rect: cells.weekly,
            accent: accent,
            durationSeconds: 7 * 86_400,
            segmentCount: 7
        )
        if title == "GEMINI" {
            drawText("GEMINI · UTILISATION DE L’ABONNEMENT", in: NSRect(x: rect.minX + 10, y: rect.minY + 131, width: rect.width - 20, height: 12), font: .systemFont(ofSize: 9), color: accent)
            return
        }
        if let compactWindow {
            var quotaRect = rect
            quotaRect.size.width -= 100
            drawCompactQuota(label: compactLabel, window: compactWindow, rect: quotaRect, accent: accent)
            drawText("RESETS: \(provider.bankedResets.map(String.init) ?? "—") ›", in: NSRect(x: rect.maxX - 100, y: rect.minY + 120, width: 90, height: 14), font: .monospacedDigitSystemFont(ofSize: 9, weight: .bold), color: accent, alignment: .right)
        } else {
            drawResetCount(label: compactLabel, count: compactCount, rect: rect, accent: accent)
        }
        for (index, line) in creditLines(provider, codex: codex).enumerated() {
            let credits = codex && index == 1 ? provider.apiCredits : provider.credits
            drawText(line, in: NSRect(x: rect.minX + 10, y: rect.minY + 135 + CGFloat(index * 12), width: rect.width - 20, height: 12),
                     font: .monospacedDigitSystemFont(ofSize: 9, weight: .medium),
                     color: credits?["status"] as? String == "stale" ? amberColor : accent)
        }
    }

    private func drawQuotaCell(
        label: String,
        window: QuotaWindow,
        rect: NSRect,
        accent: NSColor,
        durationSeconds: Int,
        segmentCount: Int
    ) {
        cellColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
        drawText(
            label,
            in: NSRect(x: rect.minX + 8, y: rect.minY + 5, width: rect.width - 16, height: 11),
            font: .systemFont(ofSize: 7.5, weight: .bold),
            color: mutedColor
        )
        drawMiniScreenText(
            remainingText(window),
            in: NSRect(x: rect.minX + 8, y: rect.minY + 19, width: rect.width - 16, height: 25),
            scale: 3,
            color: quotaColor(window.remainingPercent)
        )
        drawText(
            window.remainingPercent == nil ? "NON FOURNI" : "LIBRE",
            in: NSRect(x: rect.minX + 8, y: rect.minY + 31, width: rect.width - 16, height: 10),
            font: .systemFont(ofSize: 7, weight: .semibold),
            color: mutedColor,
            alignment: .right
        )
        drawBar(
            in: NSRect(x: rect.minX + 8, y: rect.minY + 46, width: rect.width - 16, height: 6),
            percent: window.remainingPercent,
            accent: accent
        )
        drawTimeSegments(
            in: NSRect(x: rect.minX + 8, y: rect.minY + 54, width: rect.width - 16, height: 4),
            expectedPercent: expectedRemainingPercent(window, durationSeconds: durationSeconds),
            count: segmentCount,
            accent: accent
        )
        drawText(
            "RESET \(resetCountdown(window))",
            in: NSRect(x: rect.minX + 8, y: rect.minY + 62, width: rect.width - 16, height: 14),
            font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            color: mutedColor
        )
    }

    private func drawTimeSegments(in rect: NSRect, expectedPercent: CGFloat?, count: Int, accent: NSColor) {
        let gap: CGFloat = 2
        let width = (rect.width - CGFloat(count - 1) * gap) / CGFloat(count)
        let filled = expectedPercent.map { $0 / 100 * CGFloat(count) } ?? 0
        for index in 0..<count {
            let segment = NSRect(
                x: rect.minX + CGFloat(index) * (width + gap),
                y: rect.minY,
                width: width,
                height: rect.height
            )
            trackColor.setFill()
            NSBezierPath(roundedRect: segment, xRadius: 2, yRadius: 2).fill()
            let fraction = max(0, min(1, filled - CGFloat(index)))
            guard fraction > 0 else { continue }
            accent.withAlphaComponent(0.72).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: segment.minX, y: segment.minY, width: segment.width * fraction, height: segment.height),
                xRadius: 2,
                yRadius: 2
            ).fill()
        }
    }

    private func drawBar(in rect: NSRect, percent: Int?, accent: NSColor) {
        trackColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        guard let percent, percent > 0 else { return }
        let fill = NSRect(x: rect.minX, y: rect.minY, width: rect.width * CGFloat(percent) / 100, height: rect.height)
        (percent > 50 ? accent : quotaColor(percent)).setFill()
        NSBezierPath(roundedRect: fill, xRadius: fill.height / 2, yRadius: fill.height / 2).fill()
    }

    private func drawCompactQuota(label: String, window: QuotaWindow, rect: NSRect, accent: NSColor) {
        let y = rect.minY + 121
        drawText(
            label,
            in: NSRect(x: rect.minX + 10, y: y, width: 42, height: 12),
            font: .systemFont(ofSize: 8, weight: .bold),
            color: mutedColor
        )
        drawBar(
            in: NSRect(x: rect.minX + 53, y: y + 2, width: rect.width - 93, height: 7),
            percent: window.remainingPercent,
            accent: accent
        )
        drawMiniScreenText(
            remainingText(window),
            in: NSRect(x: rect.maxX - 38, y: y - 1, width: 28, height: 13),
            color: quotaColor(window.remainingPercent),
            alignment: .right
        )
    }

    private func drawResetCount(label: String, count: Int?, rect: NSRect, accent: NSColor) {
        let y = rect.minY + 121
        drawText(
            label,
            in: NSRect(x: rect.minX + 10, y: y, width: 46, height: 12),
            font: .systemFont(ofSize: 8, weight: .bold),
            color: mutedColor
        )
        let value = count.map(String.init) ?? "—"
        drawText(
            value,
            in: NSRect(x: rect.minX + 57, y: y - 1, width: 18, height: 13),
            font: .monospacedDigitSystemFont(ofSize: 8, weight: .bold),
            color: accent
        )
        for index in 0..<min(count ?? 0, 6) {
            accent.setFill()
            NSBezierPath(
                roundedRect: NSRect(x: rect.minX + 79 + CGFloat(index) * 14, y: y + 2, width: 10, height: 7),
                xRadius: 3.5,
                yRadius: 3.5
            ).fill()
        }
        drawText("Voir les dates ›", in: NSRect(x: rect.maxX - 112, y: y, width: 102, height: 12), font: .systemFont(ofSize: 9, weight: .medium), color: accent, alignment: .right)
    }

    private func quotaColor(_ percent: Int?) -> NSColor {
        guard let percent else { return mutedColor }
        if percent <= 20 { return redColor }
        if percent <= 50 { return amberColor }
        return greenColor
    }

    private func drawMiniScreenText(
        _ value: String,
        in rect: NSRect,
        scale: CGFloat = 1,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let characters = Array(value == "—%" ? "--" : value)
        let width = CGFloat(max(0, characters.count * 6 - 1)) * scale
        let x = alignment == .right ? rect.maxX - width
            : alignment == .center ? rect.midX - width / 2
            : rect.minX
        color.setFill()
        for (index, character) in characters.enumerated() {
            let columns = miniScreenGlyphs[character] ?? miniScreenGlyphs["?"]!
            for (column, bits) in columns.enumerated() {
                for row in 0..<8 where bits & (1 << row) != 0 {
                    NSRect(
                        x: x + CGFloat(index * 6 + column) * scale,
                        y: rect.minY + CGFloat(row) * scale,
                        width: scale,
                        height: scale
                    ).fill()
                }
            }
        }
    }

    private func statusColor(_ status: String) -> NSColor {
        status == "ok" ? greenColor : status == "stale" ? amberColor : redColor
    }

    private func drawAPIStatus(y: CGFloat) {
        let color = apiOnline ? greenColor : redColor
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: 22, y: y + 4, width: 7, height: 7)).fill()
        let status = "  -  \(apiOnline ? "En ligne" : "Hors ligne")"
        let address = "[\(snapshot?.apiAddress ?? "port 8788")]"
        let maxAddressLength = max(3, Int((bounds.width - 118 - CGFloat(status.count * 12)) / 9))
        let endpoint = address.count > maxAddressLength ? String(address.prefix(maxAddressLength - 3)) + "..." : address
        let parts: [(String, CGFloat, NSColor)] = [
            ("API  ", 2, mutedColor),
            (endpoint, 1.5, mutedColor.withAlphaComponent(0.72)),
            (status, 2, color),
        ]
        var x: CGFloat = 36
        for (text, scale, tint) in parts {
            drawMiniScreenText(text, in: NSRect(x: x, y: y + (scale < 2 ? 2 : 0), width: bounds.width - x - 22, height: 16), scale: scale, color: tint)
            x += CGFloat(text.count * 6) * scale
        }
    }

    private func drawText(
        _ text: String,
        in rect: NSRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        (text as NSString).draw(
            in: rect,
            withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]
        )
    }
}

@MainActor
private final class MenuController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let compactStatus = CompactStatusView(frame: .zero)
    private let codexStatus = NSMenuItem(title: "Codex : vérification…", action: nil, keyEquivalent: "")
    private let claudeStatus = NSMenuItem(title: "Claude : vérification…", action: nil, keyEquivalent: "")
    private let dashboard = QuotaDashboardView(frame: NSRect(x: 0, y: 0, width: 640, height: 250))
    private let persistentDashboard = QuotaDashboardView(frame: NSRect(x: 0, y: 0, width: 640, height: 250))
    private let showCodexItem = NSMenuItem(title: "Afficher Codex", action: nil, keyEquivalent: "")
    private let showClaudeItem = NSMenuItem(title: "Afficher Claude", action: nil, keyEquivalent: "")
    private let showStatusIconsItem = NSMenuItem(title: "Afficher les icônes", action: nil, keyEquivalent: "")
    private let statusCodexItem = NSMenuItem(title: "Afficher Codex", action: nil, keyEquivalent: "")
    private let statusClaudeItem = NSMenuItem(title: "Afficher Claude", action: nil, keyEquivalent: "")
    private var statusLimitItems: [NSMenuItem] = []
    private var statusDefaults = UserDefaults.standard
    private let persistentWindowItem = NSMenuItem(title: "Afficher une fenêtre permanente", action: nil, keyEquivalent: "")
    private let alwaysOnTopItem = NSMenuItem(title: "Toujours au premier plan", action: nil, keyEquivalent: "")
    private let refreshItem = NSMenuItem(title: "Actualiser les quotas", action: nil, keyEquivalent: "r")
    private let sourceItem = NSMenuItem(title: "Source des quotas…", action: nil, keyEquivalent: "")
    private let sleepItem = NSMenuItem(title: "Veille des mini-écrans…", action: nil, keyEquivalent: "")
    private var designerWindow: DesignerWindow?
    private let copyAPIItem = NSMenuItem(title: "Copier la configuration API", action: nil, keyEquivalent: "")
    private let serverKeyItem = NSMenuItem(title: "Clé API de ce Mac…", action: nil, keyEquivalent: "")
    private let autoLaunchItem = NSMenuItem(title: "Démarrer l’API avec la session", action: nil, keyEquivalent: "")
    private let updatesItem = NSMenuItem(title: "Mises à jour", action: nil, keyEquivalent: "")
    private let checkUpdateItem = NSMenuItem(title: "Vérifier les mises à jour…", action: nil, keyEquivalent: "")
    private let automaticUpdateItem = NSMenuItem(title: "Vérifier automatiquement", action: nil, keyEquivalent: "")
    private let diagnosticsItem = NSMenuItem(title: "Partager les erreurs techniques", action: nil, keyEquivalent: "")
    private let connectionsItem = NSMenuItem(title: "Connexions", action: nil, keyEquivalent: "")
    private let claudeActionItem = NSMenuItem(title: "Autoriser Claude Desktop…", action: nil, keyEquivalent: "")
    private let bridgeLabel = "com.pducharme.quota-display"
    private let menuLabel = "com.pducharme.quota-display-menu"
    private let launchDomain = "gui/\(getuid())"
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
    private var codexConnected: Bool?
    private var claudeConnected: Bool?
    private var snapshot: QuotaSnapshot?
    private var bridgeOnline = false
    private var checking = false
    private var quotaRequestID: UUID?
    private var quotaRetry: DispatchWorkItem?
    private var refreshingClaudeDesktop = false
    private var webReaders = [WebQuotaSite: WebQuotaWindow]()
    private var webQuotaRefreshes = [String: UUID]()
    private var lastGeminiRead: (at: Date, detail: String)?
    private let openAIPlatformItem = NSMenuItem(title: "Connecter OpenAI Platform…", action: nil, keyEquivalent: "")
    private let claudeConsoleItem = NSMenuItem(title: "Connecter Claude Console…", action: nil, keyEquivalent: "")
    private var claudeDesktopCredential: ClaudeDesktopCredential?
    private var autoPrompted = Set<String>()
    private var persistentPanel: NSPanel?
    private var displayRevision = 0

    private var appSupportURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Quota Display")

    private var claudeVisible: Bool {
        statusDefaults.bool(forKey: showClaudePreference) || statusDefaults.bool(forKey: statusClaudePreference)
    }

    private var claudeAuthenticationURL: URL {
        appSupportURL.appendingPathComponent("claude-authentication-required")
    }

    private var claudeAuthenticationRequired: Bool {
        FileManager.default.fileExists(atPath: claudeAuthenticationURL.path)
    }

    private func syncClaudeVisibility() {
        let disabled = appSupportURL.appendingPathComponent("claude-disabled")
        do {
            try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
            if claudeVisible {
                if FileManager.default.fileExists(atPath: disabled.path) { try FileManager.default.removeItem(at: disabled) }
            } else {
                if !FileManager.default.fileExists(atPath: disabled.path) { try writePrivate("disabled", to: disabled) }
                claudeDesktopCredential = nil
            }
        } catch {
            QuotaDiagnostics.shared.capture("claude_visibility", failure: QuotaDiagnostics.failure(error), remote: false)
        }
        claudeActionItem.isEnabled = claudeVisible
        claudeConsoleItem.isEnabled = claudeVisible && !configuredBridgeSource.remote
        openAIPlatformItem.isEnabled = !configuredBridgeSource.remote
        if !claudeVisible { claudeStatus.title = "Claude : masqué" }
    }

    private func requireClaudeAuthentication(remote: Bool = false) {
        guard claudeVisible else { return }
        if !remote {
            claudeDesktopCredential = nil
            do {
                try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
                if !claudeAuthenticationRequired { try writePrivate("required", to: claudeAuthenticationURL) }
            } catch {
                QuotaDiagnostics.shared.capture("claude_authentication_state", failure: QuotaDiagnostics.failure(error), remote: false)
            }
        }
        claudeConnected = false
        setStatus(provider: "claude", text: remote ? "connexion requise sur le Mac source" : "connexion requise")
        renderStatusTitle()
        guard autoPrompted.insert("claude-authentication").inserted,
              !CommandLine.arguments.contains("--self-test") else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.claudeVisible, self.configuredBridgeSource.remote == remote else { return }
            let alert = NSAlert()
            alert.messageText = "Connexion Claude requise"
            alert.informativeText = remote
                ? "Reconnectez Claude dans le Companion du Mac source. Les quotas Claude sont en pause jusqu’à la reconnexion."
                : "La connexion Claude est absente ou expirée. Les lectures sont en pause jusqu’à la reconnexion."
            alert.addButton(withTitle: remote ? "OK" : "Se connecter…")
            if !remote { alert.addButton(withTitle: "Plus tard") }
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn && !remote { self.loginClaude() }
        }
    }

    private var claudeDesktopAuthorizationURL: URL {
        appSupportURL.appendingPathComponent("claude-desktop-authorized")
    }

    private var claudeDesktopQuotaURL: URL {
        appSupportURL.appendingPathComponent("claude-desktop-quotas.json")
    }

    private var claudeDesktopAuthorized: Bool {
        FileManager.default.fileExists(atPath: claudeDesktopAuthorizationURL.path)
    }

    private var bundledApplicationIcon: NSImage? {
        Bundle.main.url(forResource: "QuotaDisplay", withExtension: "icns")
            .flatMap(NSImage.init(contentsOf:))
    }

    private var configuredBridgeSource: (url: URL, tokenURL: URL, remote: Bool) {
        let sourceFile = appSupportURL.appendingPathComponent("source-host")
        if
            let value = try? String(contentsOf: sourceFile, encoding: .utf8),
            let url = bridgeBaseURL(from: value),
            !isLocalBridge(url)
        {
            return (url, appSupportURL.appendingPathComponent("source-token"), true)
        }
        return (bridgeBaseURL(from: nil)!, appSupportURL.appendingPathComponent("token"), false)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard claimSingleInstance() else {
            NSApp.terminate(nil)
            return
        }
        UserDefaults.standard.register(defaults: [
            showCodexPreference: true,
            showClaudePreference: true,
            showStatusIconsPreference: true,
            persistentWindowPreference: false,
            alwaysOnTopPreference: false,
        ])
        migrateStatusPreferences()
        NSApp.setActivationPolicy(.accessory)
        if let icon = bundledApplicationIcon {
            NSImage(named: NSImage.applicationIconName)?.setName(nil)
            _ = icon.setName(NSImage.applicationIconName)
            NSApp.applicationIconImage = icon
        }
        NSApp.mainMenu = applicationMenu()
        configureMenu()
        restartBridgeAfterUpdateIfNeeded()
        checkAuthentication(autoPrompt: true)
        refreshClaudeDesktopIfAuthorized()
        refreshClaudeConsoleCredits()
        refreshOpenAICredits()
        refreshWebQuotas()
        loadAutoLaunchState()
        loadQuotas()
        let iconTimer = Timer(timeInterval: 0.9, target: self, selector: #selector(animateProviderIcons), userInfo: nil, repeats: true)
        iconTimer.tolerance = 0.05
        RunLoop.main.add(iconTimer, forMode: .common)
        RunLoop.main.add(iconTimer, forMode: .eventTracking)
        _ = quotaTimer(interval: 60) { [weak self] _ in
            Task { @MainActor in self?.loadQuotas() }
        }
        _ = quotaTimer(interval: 300) { [weak self] _ in
            Task { @MainActor in
                self?.checkAuthentication(autoPrompt: true)
                self?.refreshClaudeDesktopIfAuthorized()
                self?.refreshClaudeConsoleCredits()
                self?.refreshOpenAICredits()
                self?.refreshWebQuotas()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(resumeQuotaRefresh), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    @objc private func resumeQuotaRefresh() {
        loadQuotas()
        refreshQuotas()
    }

    @objc private func toggleDiagnostics() {
        do {
            if FileManager.default.fileExists(atPath: QuotaDiagnostics.disabledURL.path) {
                try FileManager.default.removeItem(at: QuotaDiagnostics.disabledURL)
            } else {
                try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
                try writePrivate("disabled", to: QuotaDiagnostics.disabledURL)
            }
            diagnosticsItem.state = FileManager.default.fileExists(atPath: QuotaDiagnostics.disabledURL.path) ? .off : .on
        } catch { showSourceError("Le réglage de diagnostic n’a pas pu être enregistré.") }
    }

    @objc private func animateProviderIcons() {
        dashboard.animateProviderIcons()
        persistentDashboard.animateProviderIcons()
    }

    private func configureMenu() {
        for view in [dashboard, persistentDashboard] {
            view.refreshButton.target = self
            view.refreshButton.action = #selector(refreshQuotas)
        }
        if let button = statusItem.button {
            button.image = nil
            button.title = ""
            button.setAccessibilityLabel("Quotas Codex et Claude")
            button.toolTip = "Quota Display"
            compactStatus.frame = button.bounds
            compactStatus.autoresizingMask = [.width, .height]
            button.addSubview(compactStatus)
        }
        statusItem.length = compactStatus.contentWidth
        statusItem.isVisible = true
        let menu = NSMenu()
        menu.delegate = self
        let dashboardItem = NSMenuItem()
        dashboardItem.view = dashboard
        menu.addItem(dashboardItem)
        menu.addItem(.separator())
        let options = NSMenu(title: "Paramètres")
        refreshItem.target = self
        refreshItem.action = #selector(refreshQuotas)
        options.addItem(refreshItem)
        options.addItem(.separator())
        let display = NSMenu(title: "Affichage")
        showCodexItem.target = self
        showCodexItem.action = #selector(toggleCodexVisibility)
        display.addItem(showCodexItem)
        showClaudeItem.target = self
        showClaudeItem.action = #selector(toggleClaudeVisibility)
        display.addItem(showClaudeItem)
        display.addItem(.separator())
        persistentWindowItem.target = self
        persistentWindowItem.action = #selector(togglePersistentWindow)
        display.addItem(persistentWindowItem)
        alwaysOnTopItem.target = self
        alwaysOnTopItem.action = #selector(toggleAlwaysOnTop)
        display.addItem(alwaysOnTopItem)
        options.addItem(withTitle: "Affichage", action: nil, keyEquivalent: "").submenu = display
        options.addItem(withTitle: "Barre de menus", action: nil, keyEquivalent: "").submenu = makeStatusMenu()
        let api = NSMenu(title: "API et connexions")
        sourceItem.target = self
        sourceItem.action = #selector(chooseQuotaSource)
        api.addItem(sourceItem)
        copyAPIItem.target = self
        copyAPIItem.action = #selector(copyAPIConfiguration)
        copyAPIItem.toolTip = "Copie l’adresse et le jeton nécessaires aux mini-écrans et aux Companions distants."
        api.addItem(copyAPIItem)
        serverKeyItem.target = self
        serverKeyItem.action = #selector(editServerAPIKey)
        api.addItem(serverKeyItem)
        autoLaunchItem.target = self
        autoLaunchItem.action = #selector(toggleAutoLaunch)
        autoLaunchItem.state = .mixed
        autoLaunchItem.toolTip = "Contrôle le démarrage du pont API Python à la prochaine ouverture de session."
        api.addItem(autoLaunchItem)
        let updates = NSMenu()
        checkUpdateItem.target = self
        checkUpdateItem.action = #selector(checkUpdates)
        updates.addItem(checkUpdateItem)
        automaticUpdateItem.target = self
        automaticUpdateItem.action = #selector(toggleAutomaticUpdateChecks)
        automaticUpdateItem.state = updaterController.updater.automaticallyChecksForUpdates ? .on : .off
        updates.addItem(automaticUpdateItem)
        updates.addItem(.separator())
        diagnosticsItem.target = self
        diagnosticsItem.action = #selector(toggleDiagnostics)
        diagnosticsItem.state = FileManager.default.fileExists(atPath: QuotaDiagnostics.disabledURL.path) ? .off : .on
        diagnosticsItem.toolTip = "Envoie les erreurs, l’étape, les codes et catégories de refus filtrés, la version et l’ancienneté des quotas à GlitchTip. Aucun journal brut, jeton, compte ou contenu de conversation."
        updates.addItem(diagnosticsItem)
        updatesItem.submenu = updates
        let connections = NSMenu()
        codexStatus.isEnabled = false
        claudeStatus.isEnabled = false
        connections.addItem(codexStatus)
        let reconnectCodex = NSMenuItem(title: "Reconnecter Codex…", action: #selector(loginCodex), keyEquivalent: "")
        reconnectCodex.target = self
        connections.addItem(reconnectCodex)
        openAIPlatformItem.target = self
        openAIPlatformItem.action = #selector(connectOpenAIPlatform)
        openAIPlatformItem.toolTip = "Connectez l’organisation API liée à votre abonnement. Les montants et dates des crédits mensuels sont partagés avec vos clients."
        connections.addItem(openAIPlatformItem)
        let removeOpenAI = NSMenuItem(title: "Déconnecter OpenAI Platform", action: #selector(disconnectOpenAI), keyEquivalent: "")
        removeOpenAI.target = self
        connections.addItem(removeOpenAI)
        connections.addItem(.separator())
        connections.addItem(claudeStatus)
        claudeActionItem.target = self
        claudeActionItem.action = #selector(loginClaude)
        connections.addItem(claudeActionItem)
        claudeConsoleItem.target = self
        claudeConsoleItem.action = #selector(connectClaudeConsole)
        claudeConsoleItem.toolTip = "Connectez votre organisation dans la fenêtre du Companion pour actualiser les crédits API."
        connections.addItem(claudeConsoleItem)
        let removeConsole = NSMenuItem(title: "Déconnecter Claude Console", action: #selector(disconnectConsole), keyEquivalent: "")
        removeConsole.target = self
        connections.addItem(removeConsole)
        connections.addItem(.separator())
        for provider in ["gemini", "grok"] {
            let item = NSMenuItem(title: provider == "gemini" ? "Connecter Gemini…" : "Autoriser Grok via Chrome…", action: #selector(connectWebQuota(_:)), keyEquivalent: "")
            item.representedObject = provider
            item.target = self
            connections.addItem(item)
            if provider == "gemini" {
                let status = NSMenuItem(title: "Dernière lecture Gemini…", action: #selector(showGeminiRead(_:)), keyEquivalent: "")
                status.representedObject = provider
                status.target = self
                connections.addItem(status)
            }
            let disconnect = NSMenuItem(title: "Déconnecter \(provider.capitalized)", action: #selector(disconnectWebQuota(_:)), keyEquivalent: "")
            disconnect.representedObject = provider
            disconnect.target = self
            connections.addItem(disconnect)
        }
        connectionsItem.submenu = connections
        api.addItem(.separator())
        api.addItem(connectionsItem)
        options.addItem(withTitle: "API et connexions", action: nil, keyEquivalent: "").submenu = api
        let screens = NSMenu(title: "Mini-écrans")
        let designerItem = NSMenuItem(title: "Designer…", action: #selector(openDesigner), keyEquivalent: "")
        designerItem.target = self
        screens.addItem(designerItem)
        sleepItem.target = self
        sleepItem.action = #selector(chooseDisplaySleep)
        screens.addItem(sleepItem)
        options.addItem(withTitle: "Mini-écrans", action: nil, keyEquivalent: "").submenu = screens
        options.addItem(updatesItem)
        options.addItem(.separator())
        let aboutItem = NSMenuItem(title: "À propos de Quota Display", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        options.addItem(aboutItem)
        let quitItem = NSMenuItem(title: "Quitter Quota Display", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        options.addItem(quitItem)
        let optionsItem = NSMenuItem(title: "Paramètres", action: nil, keyEquivalent: "")
        optionsItem.submenu = options
        menu.addItem(optionsItem)
        statusItem.menu = menu
        updateSourceItems()
        applyDisplayPreferences()
    }

    private func applyDisplayPreferences(showWindow: Bool = false) {
        let defaults = UserDefaults.standard
        let showCodex = defaults.bool(forKey: showCodexPreference)
        let showClaude = defaults.bool(forKey: showClaudePreference)

        showCodexItem.state = showCodex ? .on : .off
        showClaudeItem.state = showClaude ? .on : .off
        persistentWindowItem.state = defaults.bool(forKey: persistentWindowPreference) ? .on : .off
        alwaysOnTopItem.state = defaults.bool(forKey: alwaysOnTopPreference) ? .on : .off

        dashboard.showCodex = showCodex
        dashboard.showClaude = showClaude
        persistentDashboard.showCodex = showCodex
        persistentDashboard.showClaude = showClaude
        applyStatusPreferences()
        persistentPanel?.level = defaults.bool(forKey: alwaysOnTopPreference) ? .floating : .normal
        if defaults.bool(forKey: persistentWindowPreference) {
            showPersistentDashboard(activate: showWindow)
        } else {
            persistentPanel?.orderOut(nil)
        }
        renderStatusTitle()
    }

    @objc private func toggleCodexVisibility() {
        let defaults = UserDefaults.standard
        let next = !defaults.bool(forKey: showCodexPreference)
        guard next || defaults.bool(forKey: showClaudePreference) else {
            NSSound.beep()
            return
        }
        defaults.set(next, forKey: showCodexPreference)
        displayRevision += 1
        applyDisplayPreferences()
        syncDisplayPreferences()
    }

    @objc private func toggleClaudeVisibility() {
        let defaults = UserDefaults.standard
        let next = !defaults.bool(forKey: showClaudePreference)
        guard next || defaults.bool(forKey: showCodexPreference) else {
            NSSound.beep()
            return
        }
        defaults.set(next, forKey: showClaudePreference)
        displayRevision += 1
        applyDisplayPreferences()
        syncDisplayPreferences()
    }

    private func migrateStatusPreferences() {
        let both = statusDefaults.bool(forKey: showCodexPreference) && statusDefaults.bool(forKey: showClaudePreference)
        for (key, old) in [(statusCodexPreference, showCodexPreference), (statusClaudePreference, showClaudePreference)] {
            if statusDefaults.object(forKey: key) == nil {
                statusDefaults.set(statusDefaults.bool(forKey: old), forKey: key)
            }
        }
        for key in [statusCodexLimitsPreference, statusClaudeLimitsPreference] where statusDefaults.object(forKey: key) == nil {
            statusDefaults.set((both ? [StatusLimit.fiveHour, .weekly] : [.weekly]).map { $0.rawValue }, forKey: key)
        }
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu(title: "Barre de menus")
        showStatusIconsItem.target = self
        showStatusIconsItem.action = #selector(toggleStatusIcons)
        menu.addItem(showStatusIconsItem)
        menu.addItem(.separator())
        statusLimitItems.removeAll()
        for codex in [true, false] {
            let provider = NSMenu(title: codex ? "Codex" : "Claude")
            let visibility = codex ? statusCodexItem : statusClaudeItem
            visibility.target = self
            visibility.action = #selector(toggleStatusProvider(_:))
            provider.addItem(visibility)
            provider.addItem(.separator())
            for (index, limit) in StatusLimit.allCases.enumerated() where !codex || limit != .fableWeekly {
                let item = NSMenuItem(title: limit.title, action: #selector(toggleStatusLimit(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.representedObject = codex ? statusCodexLimitsPreference : statusClaudeLimitsPreference
                provider.addItem(item)
                statusLimitItems.append(item)
            }
            menu.addItem(withTitle: provider.title, action: nil, keyEquivalent: "").submenu = provider
        }
        return menu
    }

    private func applyStatusPreferences() {
        compactStatus.showCodex = statusDefaults.bool(forKey: statusCodexPreference)
        compactStatus.showClaude = statusDefaults.bool(forKey: statusClaudePreference)
        if !compactStatus.showCodex && !compactStatus.showClaude { compactStatus.showCodex = true }
        compactStatus.showIcons = statusDefaults.bool(forKey: showStatusIconsPreference)
        compactStatus.codexLimits = StatusLimit.selected(statusDefaults.stringArray(forKey: statusCodexLimitsPreference), codex: true)
        compactStatus.claudeLimits = StatusLimit.selected(statusDefaults.stringArray(forKey: statusClaudeLimitsPreference), codex: false)
        statusCodexItem.state = compactStatus.showCodex ? .on : .off
        statusClaudeItem.state = compactStatus.showClaude ? .on : .off
        showStatusIconsItem.state = compactStatus.showIcons ? .on : .off
        for item in statusLimitItems {
            let selected = item.representedObject as? String == statusCodexLimitsPreference ? compactStatus.codexLimits : compactStatus.claudeLimits
            item.state = selected.contains(StatusLimit.allCases[item.tag]) ? .on : .off
        }
        syncClaudeVisibility()
    }

    @objc private func toggleStatusProvider(_ sender: NSMenuItem) {
        let codex = sender === statusCodexItem
        let key = codex ? statusCodexPreference : statusClaudePreference
        let otherShown = codex ? compactStatus.showClaude : compactStatus.showCodex
        let next = !(codex ? compactStatus.showCodex : compactStatus.showClaude)
        guard next || otherShown else { NSSound.beep(); return }
        statusDefaults.set(next, forKey: key)
        applyStatusPreferences()
        renderStatusTitle()
    }

    @objc private func toggleStatusLimit(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              [statusCodexLimitsPreference, statusClaudeLimitsPreference].contains(key),
              StatusLimit.allCases.indices.contains(sender.tag) else { return }
        let limit = StatusLimit.allCases[sender.tag]
        var selected = StatusLimit.selected(statusDefaults.stringArray(forKey: key), codex: key == statusCodexLimitsPreference)
        if selected.contains(limit) {
            guard selected.count > 1 else { NSSound.beep(); return }
            selected.removeAll { $0 == limit }
        } else { selected.append(limit) }
        statusDefaults.set(selected.map { $0.rawValue }, forKey: key)
        applyStatusPreferences()
        renderStatusTitle()
    }

    static func testStatusPreferences(snapshot: QuotaSnapshot?) {
        let suite = "quota-status-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let controller = MenuController()
        controller.appSupportURL = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        controller.statusDefaults = defaults
        controller.snapshot = snapshot
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: controller.appSupportURL)
            NSStatusBar.system.removeStatusItem(controller.statusItem)
        }
        defaults.register(defaults: [showCodexPreference: true, showClaudePreference: true, showStatusIconsPreference: true])
        controller.migrateStatusPreferences()
        let menu = controller.makeStatusMenu()
        controller.applyStatusPreferences()
        precondition(menu.items.compactMap { $0.submenu?.title } == ["Codex", "Claude"])
        precondition(controller.statusLimitItems.count == 5)
        func click(_ item: NSMenuItem) {
            precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
        }
        let claudeItems = controller.statusLimitItems.filter { $0.representedObject as? String == statusClaudeLimitsPreference }
        click(claudeItems[2])
        precondition(controller.compactStatus.percentageText(codex: false) == "100/85/72%")
        click(claudeItems[0])
        click(claudeItems[1])
        precondition(controller.compactStatus.percentageText(codex: false) == "72%")
        precondition(claudeItems[2].state == .on && claudeItems[0].state == .off)
        click(controller.statusCodexItem)
        precondition(!controller.compactStatus.showCodex && controller.compactStatus.showClaude)
        click(controller.showStatusIconsItem)
        precondition(!controller.compactStatus.showIcons)
        precondition(defaults.bool(forKey: showCodexPreference) && defaults.bool(forKey: showClaudePreference))
        controller.migrateStatusPreferences()
        controller.applyStatusPreferences()
        let persisted = UserDefaults(suiteName: suite)!
        precondition(persisted.stringArray(forKey: statusClaudeLimitsPreference) == [StatusLimit.fableWeekly.rawValue])
        precondition(!persisted.bool(forKey: statusCodexPreference) && !persisted.bool(forKey: showStatusIconsPreference))
        precondition(controller.compactStatus.accessibilitySummary.contains("Fable"))
        let disabled = controller.appSupportURL.appendingPathComponent("claude-disabled").path
        for (interface, menuBar) in [(false, false), (false, true), (true, false), (true, true)] {
            defaults.set(interface, forKey: showClaudePreference)
            defaults.set(menuBar, forKey: statusClaudePreference)
            controller.applyStatusPreferences()
            precondition(controller.claudeVisible == (interface || menuBar))
            precondition(FileManager.default.fileExists(atPath: disabled) == !(interface || menuBar))
            precondition(controller.claudeActionItem.isEnabled == (interface || menuBar))
        }
        defaults.set(false, forKey: showClaudePreference)
        defaults.set(false, forKey: statusClaudePreference)
        controller.applyStatusPreferences()
        controller.requireClaudeAuthentication()
        precondition(!controller.claudeAuthenticationRequired)
        var refused = false
        controller.refreshClaudeDesktop(allowPrompt: true) { success, _ in refused = !success }
        precondition(refused && !controller.refreshingClaudeDesktop)
        defaults.set(true, forKey: statusClaudePreference)
        controller.applyStatusPreferences()
        controller.requireClaudeAuthentication()
        controller.requireClaudeAuthentication()
        precondition(controller.claudeAuthenticationRequired && controller.claudeConnected == false)
        precondition(controller.autoPrompted == ["claude-authentication"])
        refused = false
        controller.refreshClaudeDesktop(allowPrompt: false) { success, _ in refused = !success }
        precondition(refused && !controller.refreshingClaudeDesktop)
        try! FileManager.default.removeItem(at: controller.claudeAuthenticationURL)
        controller.requireClaudeAuthentication(remote: true)
        precondition(!controller.claudeAuthenticationRequired) // A remote account never blocks this Mac's account.
    }

    @objc private func toggleStatusIcons() {
        statusDefaults.set(!statusDefaults.bool(forKey: showStatusIconsPreference), forKey: showStatusIconsPreference)
        applyStatusPreferences()
        renderStatusTitle()
    }

    @objc private func togglePersistentWindow() {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: persistentWindowPreference), forKey: persistentWindowPreference)
        applyDisplayPreferences(showWindow: true)
    }

    @objc private func toggleAlwaysOnTop() {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: alwaysOnTopPreference), forKey: alwaysOnTopPreference)
        applyDisplayPreferences()
    }

    private func showPersistentDashboard(activate: Bool) {
        if persistentPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 250),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            panel.title = "Quota Display"
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = persistentDashboard
            panel.delegate = self
            panel.setFrameAutosaveName("QuotaDisplayPersistentWindow")
            panel.center()
            persistentPanel = panel
        }
        persistentPanel?.level = UserDefaults.standard.bool(forKey: alwaysOnTopPreference) ? .floating : .normal
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            persistentPanel?.makeKeyAndOrderFront(nil)
        } else {
            persistentPanel?.orderFrontRegardless()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === persistentPanel else { return }
        UserDefaults.standard.set(false, forKey: persistentWindowPreference)
        persistentWindowItem.state = .off
    }

    private func updateSourceItems() {
        let source = configuredBridgeSource
        if source.remote {
            let address = source.url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            sourceItem.title = "Source des quotas : \(address)…"
            connectionsItem.title = "Connexions · gérées par la source"
            connectionsItem.isEnabled = false
            codexStatus.title = "Codex : source distante"
            claudeStatus.title = "Claude : source distante"
        } else {
            sourceItem.title = "Source des quotas : ce Mac…"
            connectionsItem.title = "Connexions"
            connectionsItem.isEnabled = true
            let desktop = claudeVisible && claudeDesktopHasCredentialMaterial()
            claudeActionItem.title = desktop
                ? (claudeDesktopAuthorized ? "Reconnecter Claude Desktop…" : "Autoriser Claude Desktop…")
                : "Reconnecter Claude Code…"
        }
    }

    @objc private func copyAPIConfiguration() {
        let source = configuredBridgeSource
        guard
            let address = source.remote ? source.url.absoluteString : snapshot?.apiAddress,
            let token = try? String(contentsOf: source.tokenURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            token.count >= 16
        else {
            copyAPIItem.title = "Configuration API indisponible"
            restoreCopyAPITitle()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Adresse: \(address)\nJeton: \(token)", forType: .string)
        copyAPIItem.title = "Configuration API copiée ✓"
        restoreCopyAPITitle()
    }

    @objc private func editServerAPIKey() {
        let tokenURL = appSupportURL.appendingPathComponent("token")
        let alert = NSAlert()
        alert.messageText = "Clé API de ce Mac"
        alert.informativeText = "Les mini-écrans et les Companions connectés à ce Mac doivent utiliser cette même clé. Vous pouvez remettre une ancienne clé après une réinstallation."
            + (configuredBridgeSource.remote ? " Pour modifier la clé de votre source distante, ouvrez ce réglage sur le Mac source." : "")
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")
        let field = NSSecureTextField(string: (try? String(contentsOf: tokenURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        field.placeholderString = "Clé API : 16 à 256 caractères, sans espace"
        field.setAccessibilityLabel("Clé API du serveur de ce Mac")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let token = apiToken(field.stringValue) else {
            showSourceError("La clé doit contenir de 16 à 256 caractères non accentués, sans espace.", title: "Clé API de ce Mac")
            return
        }
        do {
            try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try writePrivate(token, to: tokenURL)
            if !configuredBridgeSource.remote { loadQuotas() }
        } catch {
            showSourceError("La clé API n’a pas pu être enregistrée.", title: "Clé API de ce Mac")
        }
    }

    private func restoreCopyAPITitle() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.copyAPIItem.title = "Copier la configuration API"
        }
    }

    @objc private func chooseDisplaySleep() {
        guard var request = bridgeRequest(path: "/v1/quotas") else {
            showSleepMessage("La configuration API n’est pas disponible.")
            return
        }
        let sourceURL = configuredBridgeSource.url
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        sleepItem.isEnabled = false
        quotaSession.dataTask(with: request) { [weak self] data, response, error in
            let failure = displaySleepResponseError(data: data, response: response, error: error)
            if failure != nil {
                NSLog("Sleep settings read failed: HTTP %ld, network error %ld",
                      (response as? HTTPURLResponse)?.statusCode ?? 0, (error as NSError?)?.code ?? 0)
            }
            let snapshot = data.flatMap(quotaSnapshot)
            DispatchQueue.main.async {
                guard let self else { return }
                self.sleepItem.isEnabled = true
                guard self.configuredBridgeSource.url == sourceURL else { return }
                if let failure {
                    self.showSleepMessage(failure)
                } else if let snapshot {
                    self.editDisplaySleep(snapshot: snapshot, sourceURL: sourceURL)
                } else {
                    self.showSleepMessage("La réponse de la source est incomplète. Réessayez dans quelques instants.")
                }
            }
        }.resume()
    }

    private func editDisplaySleep(snapshot: QuotaSnapshot, sourceURL: URL) {
        let panel = DisplaySleepPanel(schedule: snapshot.sleep ?? DisplaySleep(), snapshot: snapshot)
        guard let schedule = panel.run() else { return }
        guard configuredBridgeSource.url == sourceURL,
              var request = bridgeRequest(path: "/v1/display", method: "POST"),
              let value = try? JSONEncoder().encode(schedule),
              let object = try? JSONSerialization.jsonObject(with: value) else {
            showSleepMessage("La configuration API n’est pas disponible.")
            return
        }
        request.timeoutInterval = 15
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["sleep": object])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        sleepItem.isEnabled = false
        quotaSession.dataTask(with: request) { [weak self] data, response, error in
            let failure = displaySleepResponseError(data: data, response: response, error: error, expected: schedule)
            if failure != nil {
                NSLog("Sleep settings save failed: HTTP %ld, network error %ld",
                      (response as? HTTPURLResponse)?.statusCode ?? 0, (error as NSError?)?.code ?? 0)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.sleepItem.isEnabled = true
                guard self.configuredBridgeSource.url == sourceURL else { return }
                self.loadQuotas()
                self.showSleepMessage(failure
                    ?? "Horaire enregistré. Les mini-écrans l’appliqueront à leur prochaine synchronisation.")
            }
        }.resume()
    }

    private func showSleepMessage(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Veille des mini-écrans"
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func chooseQuotaSource() {
        let source = configuredBridgeSource
        let alert = NSAlert()
        alert.messageText = "Source des quotas"
        alert.informativeText = "Laisser l’adresse vide pour utiliser l’API de ce Mac. Le mode distant utilise la même adresse et le même jeton qu’un mini-écran."
        alert.addButton(withTitle: "Enregistrer")
        alert.addButton(withTitle: "Annuler")

        let address = NSTextField(string: source.remote ? source.url.absoluteString : "")
        address.placeholderString = "192.168.1.20:8788"
        let token = NSSecureTextField(string: "")
        token.placeholderString = source.remote ? "Laisser vide pour conserver le jeton" : "Jeton de la source distante"
        let fields = NSStackView(views: [
            NSTextField(labelWithString: "Adresse de l’API"),
            address,
            NSTextField(labelWithString: "Jeton"),
            token,
        ])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.spacing = 5
        fields.frame = NSRect(x: 0, y: 0, width: 360, height: 90)
        address.widthAnchor.constraint(equalToConstant: 360).isActive = true
        token.widthAnchor.constraint(equalToConstant: 360).isActive = true
        alert.accessoryView = fields
        alert.window.initialFirstResponder = address

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        saveQuotaSource(host: address.stringValue, token: token.stringValue)
    }

    private func saveQuotaSource(host: String, token enteredToken: String) {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingToken = (try? String(
            contentsOf: appSupportURL.appendingPathComponent("source-token"),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
        guard let url = bridgeBaseURL(from: host) else {
            showSourceError("L’adresse de l’API n’est pas valide.")
            return
        }
        let remote = !host.isEmpty && !isLocalBridge(url)
        let token = enteredToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveToken = token.isEmpty ? existingToken : token
        guard !remote || effectiveToken.count >= 16 else {
            showSourceError("Le jeton de la source distante doit contenir au moins 16 caractères.")
            return
        }

        do {
            try FileManager.default.createDirectory(at: appSupportURL, withIntermediateDirectories: true)
            try writePrivate(remote ? host : "", to: appSupportURL.appendingPathComponent("source-host"))
            if remote {
                try writePrivate(effectiveToken, to: appSupportURL.appendingPathComponent("source-token"))
            }
        } catch {
            showSourceError("La source n’a pas pu être enregistrée : \(error.localizedDescription)")
            return
        }

        if remote {
            for (_, reader) in webReaders { reader.invalidate() }
            webReaders.removeAll()
            lastGeminiRead = nil
        }
        quotaRequestID = nil
        bridgeOnline = false
        snapshot = nil
        dashboard.snapshot = nil
        dashboard.apiOnline = false
        persistentDashboard.snapshot = nil
        persistentDashboard.apiOnline = false
        updateSourceItems()
        syncClaudeVisibility()
        checkAuthentication(autoPrompt: false)
        loadQuotas()
        if !remote { refreshQuotas() }
        renderStatusTitle()
    }

    private func writePrivate(_ value: String, to url: URL) throws {
        try Data((value + "\n").utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func showSourceError(_ message: String, title: String = "Source des quotas") {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateSourceItems()
        checkUpdateItem.isEnabled = updaterController.updater.canCheckForUpdates
        automaticUpdateItem.state = updaterController.updater.automaticallyChecksForUpdates ? .on : .off
        checkAuthentication(autoPrompt: false)
        loadAutoLaunchState()
        loadQuotas()
    }

    private func checkAuthentication(autoPrompt: Bool) {
        guard !configuredBridgeSource.remote, !checking else { return }
        if claudeVisible && claudeAuthenticationRequired { requireClaudeAuthentication() }
        let checkClaude = claudeVisible && !claudeAuthenticationRequired
        checking = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let claudePath = checkClaude ? executable(named: "claude") : nil
            let codexPath = executable(named: "codex")
            let desktop = checkClaude && claudeDesktopHasCredentialMaterial()
            let cliClaude = checkClaude ? claudeState(from: run(claudePath, ["auth", "status", "--json"]))
                : AuthState(connected: false, label: "connexion requise")
            let authorized = FileManager.default.fileExists(
                atPath: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Quota Display/claude-desktop-authorized").path
            )
            let claude = cliClaude.connected || !desktop
                ? cliClaude
                : AuthState(
                    connected: authorized,
                    label: authorized ? "Claude Desktop autorisé" : "Claude Desktop à autoriser"
                )
            let codex = codexState(from: run(codexPath, ["login", "status"]))
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                self.apply(
                    claude: claude,
                    codex: codex,
                    claudeDesktopAvailable: desktop,
                    autoPrompt: autoPrompt
                )
            }
        }
    }

    private func apply(
        claude: AuthState,
        codex: AuthState,
        claudeDesktopAvailable: Bool,
        autoPrompt: Bool
    ) {
        guard !configuredBridgeSource.remote else {
            updateSourceItems()
            return
        }
        claudeConnected = claudeVisible && !claudeAuthenticationRequired && claude.connected
        codexConnected = codex.connected
        claudeStatus.title = !claudeVisible ? "Claude : masqué"
            : claudeAuthenticationRequired ? "Claude : connexion requise" : "Claude : \(claude.label)"
        codexStatus.title = "Codex : \(codex.label)"
        claudeActionItem.title = claudeAuthenticationRequired ? "Reconnecter Claude…" : claudeDesktopAvailable
            ? (claudeDesktopAuthorized ? "Reconnecter Claude Desktop…" : "Autoriser Claude Desktop…")
            : "Reconnecter Claude Code…"
        renderStatusTitle()

        if codex.connected { autoPrompted.remove("codex") }
        if autoPrompt && !codex.connected && autoPrompted.insert("codex").inserted {
            launchLogin(provider: "codex")
        }
    }

    private func renderStatusTitle() {
        let remote = configuredBridgeSource.remote
        compactStatus.snapshot = snapshot
        compactStatus.bridgeOnline = bridgeOnline
        compactStatus.codexConnected = remote ? snapshot.map { $0.codex.status != "error" && !$0.codex.authenticationRequired } : codexConnected
        compactStatus.claudeConnected = remote ? snapshot.map { $0.claude.status != "error" && !$0.claude.authenticationRequired } : claudeConnected
        statusItem.length = compactStatus.contentWidth
        compactStatus.needsDisplay = true
        let updated = snapshot?.refreshedAt.map {
            "Dernière actualisation \(dateText($0, timeOnly: true))"
        } ?? "En attente du pont"
        let tooltip = compactStatus.accessibilitySummary + "\n" + updated
        statusItem.button?.toolTip = tooltip
        statusItem.button?.setAccessibilityLabel(tooltip)
    }

    private func bridgeRequest(path: String, method: String = "GET") -> URLRequest? {
        let source = configuredBridgeSource
        guard
            let token = try? String(contentsOf: source.tokenURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            token.count >= 16,
            let url = URL(string: path, relativeTo: source.url)?.absoluteURL
        else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    @objc private func openDesigner() {
        guard let request = bridgeRequest(path: "/designer/") else {
            showSourceError("Configurez la connexion à votre source avant d’ouvrir le Designer.")
            return
        }
        if let designerWindow, designerWindow.window?.isVisible == true {
            designerWindow.showWindow(nil)
        } else {
            designerWindow = DesignerWindow(request: request)
            designerWindow?.showWindow(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func syncDisplayPreferences() {
        guard var request = bridgeRequest(path: "/v1/display", method: "POST") else {
            NSSound.beep()
            return
        }
        let defaults = UserDefaults.standard
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "codex": defaults.bool(forKey: showCodexPreference),
            "claude": defaults.bool(forKey: showClaudePreference),
        ])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        quotaSession.dataTask(with: request) { [weak self] _, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async {
                if !ok { NSSound.beep() }
                self?.loadQuotas()
            }
        }.resume()
    }

    private func loadQuotas(retryAttempt: Int = 0) {
        guard quotaRequestID == nil else { return }
        quotaRetry?.cancel()
        quotaRetry = nil
        let sourceURL = configuredBridgeSource.url
        let requestedDisplayRevision = displayRevision
        guard let request = bridgeRequest(path: "/v1/quotas") else {
            QuotaDiagnostics.shared.capture("bridge_read", failure: "configuration_unavailable", remote: configuredBridgeSource.remote)
            bridgeOnline = false
            dashboard.apiOnline = false
            persistentDashboard.apiOnline = false
            renderStatusTitle()
            return
        }
        let requestID = UUID()
        quotaRequestID = requestID
        quotaSession.dataTask(with: request) { [weak self] data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode
            let loaded = code == 200 && error == nil ? data.flatMap(quotaSnapshot(from:)) : nil
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.quotaRequestID == requestID else { return }
                self.quotaRequestID = nil
                guard self.configuredBridgeSource.url == sourceURL else { return }
                self.bridgeOnline = code == 200 && loaded != nil
                self.dashboard.apiOnline = self.bridgeOnline
                self.persistentDashboard.apiOnline = self.bridgeOnline
                if !self.bridgeOnline {
                    if let delay = quotaRetryDelay(error: error, attempt: retryAttempt) {
                        let retry = DispatchWorkItem { [weak self] in
                            guard self?.configuredBridgeSource.url == sourceURL else { return }
                            self?.loadQuotas(retryAttempt: retryAttempt + 1)
                        }
                        self.quotaRetry = retry
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
                    } else {
                        QuotaDiagnostics.shared.capture("bridge_read",
                            failure: QuotaDiagnostics.failure(error, status: code == 200 ? nil : code),
                            remote: self.configuredBridgeSource.remote)
                    }
                } else if let data {
                    for failure in quotaFreshnessFailures(data) {
                        QuotaDiagnostics.shared.capture(failure.operation, failure: "stale",
                            remote: self.configuredBridgeSource.remote, age: failure.age)
                    }
                }
                if let loaded {
                    if self.displayRevision == requestedDisplayRevision,
                       let showCodex = loaded.displayCodex,
                       let showClaude = loaded.displayClaude,
                       showCodex || showClaude {
                        UserDefaults.standard.set(showCodex, forKey: showCodexPreference)
                        UserDefaults.standard.set(showClaude, forKey: showClaudePreference)
                        self.applyDisplayPreferences()
                    }
                    self.snapshot = loaded
                    self.dashboard.snapshot = loaded
                    self.persistentDashboard.snapshot = loaded
                    if self.claudeVisible && (self.configuredBridgeSource.remote ? loaded.claude.authenticationRequired : self.claudeAuthenticationRequired) {
                        self.requireClaudeAuthentication(remote: self.configuredBridgeSource.remote)
                    } else if loaded.claude.status == "ok" && !self.claudeAuthenticationRequired {
                        self.autoPrompted.remove("claude-authentication")
                    }
                }
                self.renderStatusTitle()
            }
        }.resume()
    }

    private func loadAutoLaunchState() {
        let domain = launchDomain
        let label = bridgeLabel
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = run("/bin/launchctl", ["print-disabled", domain])
            let enabled = autoLaunchEnabled(from: result, label: label)
            DispatchQueue.main.async {
                self?.autoLaunchItem.state = enabled.map { $0 ? .on : .off } ?? .mixed
            }
        }
    }

    @objc private func toggleAutoLaunch() {
        let enable = autoLaunchItem.state != .on
        let domain = launchDomain
        let target = "\(domain)/\(bridgeLabel)"
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(bridgeLabel).plist").path
        autoLaunchItem.isEnabled = false
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = run("/bin/launchctl", [enable ? "enable" : "disable", target])
            if enable && result.status == 0 {
                let started = run("/bin/launchctl", ["kickstart", "-k", target])
                if started.status != 0 {
                    _ = run("/bin/launchctl", ["bootstrap", domain, plist])
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.autoLaunchItem.isEnabled = true
                if result.status == 0 {
                    self.autoLaunchItem.state = enable ? .on : .off
                } else {
                    self.loadAutoLaunchState()
                }
            }
        }
    }

    @objc private func checkUpdates() {
        updaterController.checkForUpdates(nil)
    }

    @objc private func toggleAutomaticUpdateChecks() {
        let enabled = !updaterController.updater.automaticallyChecksForUpdates
        updaterController.updater.automaticallyChecksForUpdates = enabled
        automaticUpdateItem.state = enabled ? .on : .off
    }

    private func claimSingleInstance() -> Bool {
        let currentPID = getpid()
        let target = "\(launchDomain)/\(menuLabel)"
        let managedPID = launchdPID(from: run("/bin/launchctl", ["print", target]).output)
        if let managedPID, managedPID != currentPID {
            return false
        }
        if let identifier = Bundle.main.bundleIdentifier {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                where app.processIdentifier != currentPID
            {
                app.terminate()
            }
        }
        return true
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let repository = "Dépôt GitHub du projet"
        let credits = NSMutableAttributedString(string: "Patrick Fortin-Ducharme\n\(repository)")
        credits.addAttribute(
            .link,
            value: URL(string: "https://github.com/pducharme/codex-claude-quota-display")!,
            range: (credits.string as NSString).range(of: repository)
        )
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.credits: credits]
        if let icon = bundledApplicationIcon {
            options[.applicationIcon] = icon
        }
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    @objc private func quitApp() {
        _ = run("/bin/launchctl", ["bootout", "\(launchDomain)/\(menuLabel)"])
        NSApp.terminate(nil)
    }

    private func restartBridgeAfterUpdateIfNeeded() {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        let key = "lastLaunchedBundleVersion"
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: key)
        defaults.set(version, forKey: key)
        let versionChanged = previous != nil && previous != version
        let bundledBridge = Bundle.main.url(forResource: "quota_bridge", withExtension: "py")
        let launchAgent = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(bridgeLabel).plist")
        DispatchQueue.global(qos: .utility).async { [launchDomain, bridgeLabel] in
            guard let installedBridge = installedBridgeURL(in: try? Data(contentsOf: launchAgent)) else { return }
            var bridgeUpdated = false
            if let resources = bundledBridge?.deletingLastPathComponent(), resources != installedBridge.deletingLastPathComponent() {
                let names = ["designer.py", "designer_integrations.py", "designer_local.py", "designer_services.py"] + ((try? FileManager.default.subpathsOfDirectory(atPath: resources.appendingPathComponent("designer").path)) ?? []).map { "designer/" + $0 }
                for name in names {
                    let source = resources.appendingPathComponent(name)
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
                    let target = installedBridge.deletingLastPathComponent().appendingPathComponent(name)
                    try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    bridgeUpdated = updateInstalledBridge(from: source, to: target) || bridgeUpdated
                }
            }
            bridgeUpdated = updateInstalledBridge(from: bundledBridge, to: installedBridge) || bridgeUpdated
            guard versionChanged || bridgeUpdated else { return }
            _ = run("/bin/launchctl", ["kickstart", "-k", "\(launchDomain)/\(bridgeLabel)"])
        }
    }

    @objc private func loginClaude() {
        guard claudeVisible, !configuredBridgeSource.remote else { return }
        autoPrompted.insert("claude-authentication")
        claudeDesktopCredential = nil
        guard claudeDesktopHasCredentialMaterial() else {
            launchLogin(provider: "claude")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Autoriser Claude Desktop"
        alert.informativeText = "Si votre session a expiré, reconnectez-vous d’abord dans Claude Desktop, puis revenez ici. macOS demandera la permission de lire « Claude Safe Storage ». Le jeton reste uniquement en mémoire."
        alert.addButton(withTitle: "Autoriser")
        alert.addButton(withTitle: "Annuler")
        let desktopApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
        if desktopApp != nil { alert.addButton(withTitle: "Ouvrir Claude Desktop") }
        let response = alert.runModal()
        if response == .alertThirdButtonReturn, let desktopApp {
            NSWorkspace.shared.open(desktopApp)
            return
        }
        guard response == .alertFirstButtonReturn else { return }
        setStatus(provider: "claude", text: "autorisation en cours…")
        refreshClaudeDesktop(allowPrompt: true) { [weak self] success, message in
            guard let self else { return }
            if success {
                self.triggerRefresh()
            } else {
                self.showLoginError(provider: "claude", message: message)
            }
        }
    }

    @objc private func loginCodex() {
        launchLogin(provider: "codex")
    }

    private func launchLogin(provider: String) {
        let path = executable(named: provider)
        guard let path else {
            setStatus(provider: provider, text: "commande introuvable")
            showLoginError(
                provider: provider,
                message: "La commande n’est pas installée sur ce Mac. Installez-la, puis réessayez."
            )
            return
        }
        let arguments = provider == "claude"
            ? ["auth", "login", "--claudeai"]
            : ["login"]
        do {
            var command = ([path] + arguments).map(shellQuoted).joined(separator: " ")
            if provider == "claude" {
                command += " && /bin/rm -f -- " + shellQuoted(claudeAuthenticationURL.path)
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("quota-display-login-\(UUID().uuidString).command")
            try "#!/bin/zsh\n/bin/rm -f -- \"$0\"\n\(command)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            guard NSWorkspace.shared.open(url) else {
                throw CocoaError(.fileNoSuchFile)
            }
            setStatus(provider: provider, text: "connexion ouverte dans Terminal")
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.checkAuthentication(autoPrompt: false)
            }
        } catch {
            setStatus(provider: provider, text: "Terminal indisponible")
            showLoginError(provider: provider, message: "Terminal n’a pas pu ouvrir la commande de connexion.")
        }
    }

    private func showLoginError(provider: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Connexion \(provider == "claude" ? "Claude Code" : "Codex")"
        alert.informativeText = message
        alert.runModal()
    }

    private func setStatus(provider: String, text: String) {
        if provider == "claude" {
            claudeStatus.title = "Claude : \(text)"
        } else {
            codexStatus.title = "Codex : \(text)"
        }
    }

    private func setRefreshAnimation(_ active: Bool) {
        dashboard.setRefreshing(active)
        persistentDashboard.setRefreshing(active)
    }

    @objc private func refreshQuotas() {
        refreshClaudeConsoleCredits()
        refreshOpenAICredits()
        refreshWebQuotas()
        setRefreshAnimation(true)
        if !configuredBridgeSource.remote && claudeVisible && !claudeAuthenticationRequired && claudeDesktopAuthorized {
            refreshClaudeDesktop(allowPrompt: false) { [weak self] _, _ in
                self?.triggerRefresh()
            }
        } else {
            triggerRefresh()
        }
    }

    private func refreshClaudeDesktopIfAuthorized() {
        guard !configuredBridgeSource.remote, claudeVisible, !claudeAuthenticationRequired, claudeDesktopAuthorized else { return }
        refreshClaudeDesktop(allowPrompt: false) { [weak self] _, _ in
            self?.triggerRefresh()
        }
    }

    @objc private func connectOpenAIPlatform() {
        refreshOpenAICredits(show: true)
    }

    private func refreshOpenAICredits(show: Bool = false) { refreshSite(.openAI, show: show) }

    private func localWebQuotaProvider(_ sender: NSMenuItem) -> String? {
        guard let provider = sender.representedObject as? String, ["gemini", "grok"].contains(provider) else { return nil }
        let source = configuredBridgeSource
        guard source.remote else { return provider }
        guard let host = source.url.host else { return nil }
        let alert = NSAlert()
        alert.messageText = "Gérer \(provider.capitalized) sur le Mac source"
        alert.informativeText = "Ce Mac reçoit les quotas de \(host). Sur ce Mac source, ouvrez Quota Display → Paramètres → API et connexions → Connexions pour gérer \(provider.capitalized)."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Ouvrir le partage d’écran")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn {
            var screenSharing = URLComponents()
            screenSharing.scheme = "vnc"
            screenSharing.host = host
            if let url = screenSharing.url { NSWorkspace.shared.open(url) }
        }
        return nil
    }

    @objc private func connectWebQuota(_ sender: NSMenuItem) {
        guard let provider = localWebQuotaProvider(sender) else { return }
        if provider == "gemini" { refreshSite(.gemini, show: true); return }
        let panel = NSOpenPanel()
        panel.title = "Autoriser \(provider.capitalized) via Chrome"
        panel.message = "Connectez \(provider.capitalized) dans Chrome, puis sélectionnez le fichier Cookies de ce profil. Seuls les cookies de ce service sont lus en mémoire pour actualiser ses quotas. Aucun onglet ne doit rester ouvert."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        let state = (try? Data(contentsOf: chromeConsoleDirectory.appendingPathComponent("Local State")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let profile = state?["profile"] as? [String: Any]
        panel.directoryURL = chromeConsoleDirectory.appendingPathComponent(chromeProfileName(profile?["last_used"]) ?? "Default")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard isChromeCookieURL(url) else { showSourceError("Choisissez le fichier Cookies dans Default ou Profile N de Google/Chrome."); return }
        do {
            let bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
            try writePrivate(bookmark.base64EncodedString(), to: appSupportURL.appendingPathComponent("chrome-\(provider)-cookies.bookmark"))
            try? FileManager.default.removeItem(at: appSupportURL.appendingPathComponent("\(provider)-quotas.json"))
            refreshWebQuotas(showProvider: provider)
        } catch { showSourceError("macOS n’a pas autorisé la lecture du fichier Cookies.") }
    }

    @objc private func showGeminiRead(_ sender: NSMenuItem) {
        guard localWebQuotaProvider(sender) == "gemini" else { return }
        let alert = NSAlert()
        alert.messageText = "Dernière lecture Gemini sur ce Mac"
        if let read = lastGeminiRead {
            let time = DateFormatter.localizedString(from: read.at, dateStyle: .short, timeStyle: .medium)
            alert.informativeText = "\(time)\n\(read.detail)"
        } else if webReaders[.gemini] != nil {
            alert.informativeText = "Lecture en cours."
        } else {
            alert.informativeText = "Aucune lecture terminée depuis le démarrage du Companion ou la dernière déconnexion."
        }
        alert.runModal()
    }

    @objc private func disconnectWebQuota(_ sender: NSMenuItem) {
        guard let provider = localWebQuotaProvider(sender) else { return }
        if provider == "gemini" { disconnectSite(.gemini); return }
        webQuotaRefreshes.removeValue(forKey: provider)
        for name in ["chrome-\(provider)-cookies.bookmark", "\(provider)-quotas.json"] {
            try? FileManager.default.removeItem(at: appSupportURL.appendingPathComponent(name))
        }
        loadQuotas()
    }

    private func refreshWebQuotas(showProvider: String? = nil) {
        guard !configuredBridgeSource.remote else { return }
        if showProvider == nil { refreshSite(.gemini) }
        let providers = ["grok"]
        for provider in providers {
            guard showProvider != nil || webQuotaRefreshes[provider] == nil else { continue }
            let bookmark = appSupportURL.appendingPathComponent("chrome-\(provider)-cookies.bookmark")
            let cache = appSupportURL.appendingPathComponent("\(provider)-quotas.json")
            guard FileManager.default.fileExists(atPath: bookmark.path) else { continue }
            let attempt = UUID()
            webQuotaRefreshes[provider] = attempt
            Task { @MainActor [weak self] in
                guard let self, self.webQuotaRefreshes[provider] == attempt else { return }
                defer {
                    if self.webQuotaRefreshes[provider] == attempt { self.webQuotaRefreshes.removeValue(forKey: provider) }
                }
                @MainActor func canPublish() -> Bool {
                    self.webQuotaRefreshes[provider] == attempt && !self.configuredBridgeSource.remote
                        && FileManager.default.fileExists(atPath: bookmark.path)
                }
                var identity: String?
                do {
                    let cookie = try loadChromeQuotaCookies(provider: provider, bookmarkURL: bookmark, allowPrompt: showProvider == provider)
                    identity = sha256(Data(cookie.utf8)).base64EncodedString()
                    let origin = "https://grok.com"
                    func read(_ path: String, body: [String: String]? = nil) async throws -> Data {
                        var request = URLRequest(url: URL(string: origin + path)!, timeoutInterval: 12)
                        request.cachePolicy = .reloadIgnoringLocalCacheData
                        request.setValue(cookie, forHTTPHeaderField: "Cookie")
                        if let body {
                            request.httpMethod = "POST"
                            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                            request.httpBody = try JSONSerialization.data(withJSONObject: body)
                        }
                        let (data, response) = try await claudeResetSession.data(for: request)
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        guard status == 200 else { throw ClaudeDesktopError.http(status) }
                        guard data.count <= 4_194_304 else { throw ClaudeDesktopError.invalidData }
                        return data
                    }
                    var responses: [String: Any] = [:]
                    for model in ["fast", "expert", "heavy", "auto"] {
                        do { responses[model] = try JSONSerialization.jsonObject(with: await read("/rest/rate-limits", body: ["modelName": model])) }
                        catch ClaudeDesktopError.http(let status) where [401, 403, 429].contains(status) { throw ClaudeDesktopError.http(status) }
                        catch { continue }
                    }
                    var subscriptions: Any = NSNull()
                    do { subscriptions = try JSONSerialization.jsonObject(with: await read("/rest/subscriptions")) }
                    catch ClaudeDesktopError.http(let status) where [401, 403].contains(status) { throw ClaudeDesktopError.http(status) }
                    catch { }
                    var result = try parseWebQuota("parseGrokUsage", arguments: [responses, subscriptions])
                    guard canPublish() else { return }
                    result["identity"] = identity
                    try self.writePrivate(String(decoding: JSONSerialization.data(withJSONObject: result), as: UTF8.self), to: cache)
                } catch {
                    guard canPublish() else { return }
                    var old = (try? Data(contentsOf: cache)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                    let authentication: Bool
                    let message: String
                    let service = provider.capitalized
                    switch error {
                    case ClaudeDesktopError.noAccount, ClaudeDesktopError.http(401), ClaudeDesktopError.http(403):
                        authentication = true
                        message = "Ouvrez \(service) dans le profil Chrome choisi et vérifiez que vous y êtes connecté."
                    case ClaudeDesktopError.keychain(_):
                        authentication = false
                        message = "Le trousseau macOS a refusé l’accès à Chrome Safe Storage. Relancez l’autorisation dans Quota Display."
                    case ClaudeDesktopError.http(let status):
                        authentication = false
                        message = "\(service) a répondu HTTP \(status) à la demande de quotas. Réessayez dans quelques minutes."
                    default:
                        authentication = false
                        if identity == nil {
                            message = "Quota Display n’a pas pu ouvrir le profil Chrome autorisé. Sélectionnez à nouveau le fichier du profil."
                        } else if error is URLError {
                            message = "Impossible de joindre \(service). Vérifiez la connexion du Mac source, puis actualisez les quotas."
                        } else if case ClaudeDesktopError.invalidData = error {
                            message = "Quota Display n’a pas pu lire les quotas dans la réponse de \(service). Vérifiez si les limites s’affichent sur le site dans Chrome."
                        } else {
                            message = "La lecture des quotas de \(service) a échoué. Réessayez depuis le Mac source."
                        }
                    }
                    if authentication || identity != old["identity"] as? String { old = [:] }
                    old["status"] = old["updated_at"] == nil ? "unavailable" : "stale"
                    old["error_reason"] = authentication ? "authentication_required" : "unavailable"
                    if let data = try? JSONSerialization.data(withJSONObject: old) { try? self.writePrivate(String(decoding: data, as: UTF8.self), to: cache) }
                    if showProvider == provider {
                        self.showSourceError(message, title: service)
                    }
                }
                self.loadQuotas()
            }
        }
    }

    @objc private func connectClaudeConsole() { refreshSite(.claudeConsole, show: true) }
    @objc private func disconnectOpenAI() {
        guard !configuredBridgeSource.remote else { return }
        disconnectSite(.openAI)
    }
    @objc private func disconnectConsole() {
        guard !configuredBridgeSource.remote else { return }
        disconnectSite(.claudeConsole)
    }
    private func refreshClaudeConsoleCredits() { refreshSite(.claudeConsole) }

    private func disconnectSite(_ site: WebQuotaSite) {
        let session = UserDefaults.standard.string(forKey: site.sessionKey).flatMap(UUID.init(uuidString:))
        UserDefaults.standard.removeObject(forKey: site.sessionKey)
        UserDefaults.standard.removeObject(forKey: site.sessionKey + ".path")
        webReaders.removeValue(forKey: site)?.invalidate()
        if site == .gemini { lastGeminiRead = nil }
        try? FileManager.default.removeItem(at: appSupportURL.appendingPathComponent(site.cacheName))
        if site == .gemini { try? FileManager.default.removeItem(at: appSupportURL.appendingPathComponent("chrome-gemini-cookies.bookmark")) }
        if site == .claudeConsole { try? FileManager.default.removeItem(at: chromeConsoleBookmarkURL) }
        if #available(macOS 14, *), let session, session != WebQuotaSite.legacyOpenAIStore {
            WKWebsiteDataStore.remove(forIdentifier: session) { _ in }
        } else if session != nil {
            let store = WKWebsiteDataStore.default()
            let domain = site.domain
            let types = WKWebsiteDataStore.allWebsiteDataTypes()
            store.fetchDataRecords(ofTypes: types) { records in
                let matches = records.filter { $0.displayName == domain || $0.displayName.hasSuffix("." + domain) }
                store.removeData(ofTypes: types, for: matches) {}
            }
        }
        loadQuotas()
    }

    private func markReadingStale(_ url: URL) {
        guard let data = try? Data(contentsOf: url),
              var previous = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              previous["updated_at"] != nil, previous["status"] as? String != "stale" else { return }
        previous["status"] = "stale"
        if let bytes = try? JSONSerialization.data(withJSONObject: previous) {
            try? writePrivate(String(decoding: bytes, as: UTF8.self), to: url)
        }
    }

    private func refreshSite(_ site: WebQuotaSite, show: Bool = false) {
        guard !configuredBridgeSource.remote, site != .claudeConsole || claudeVisible else { return }
        let defaults = UserDefaults.standard
        let cache = appSupportURL.appendingPathComponent(site.cacheName)
        let session: UUID
        if let id = defaults.string(forKey: site.sessionKey).flatMap(UUID.init(uuidString:)) {
            session = id
        } else if site == .openAI && FileManager.default.fileExists(atPath: cache.path) {
            session = WebQuotaSite.legacyOpenAIStore
            defaults.set(session.uuidString, forKey: site.sessionKey)
        } else if show {
            session = UUID()
            defaults.set(session.uuidString, forKey: site.sessionKey)
        } else {
            // Older Companions used a Chrome bookmark. Never reopen that profile for migration.
            if site == .gemini, FileManager.default.fileExists(atPath: appSupportURL.appendingPathComponent("chrome-gemini-cookies.bookmark").path),
               (try? Data(contentsOf: cache)).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["error_reason"] as? String != "authentication_required" {
                try? writePrivate(#"{"status":"unavailable","error_reason":"authentication_required"}"#, to: cache)
            }
            return
        }
        if webReaders[site] == nil {
            do {
                let script = site == .openAI ? "" : try webQuotaScript()
                let reader = script + (site == .gemini ? "\nreturn readGeminiQuotaPage();" : "\nreturn await readClaudeBillingPage();")
                let observer: String?
                switch site {
                case .openAI: observer = OpenAICreditsCapture.captureScript
                case .claudeConsole: observer = "(() => {\n" + script + "\nobserveClaudeBilling(); })();"
                case .gemini: observer = nil
                }
                webReaders[site] = WebQuotaWindow(site: site, session: session, reader: reader, observer: observer) { [weak self] result in
                    guard let self, !self.configuredBridgeSource.remote, site != .claudeConsole || self.claudeVisible,
                          defaults.string(forKey: site.sessionKey) == session.uuidString else { return }
                    let detail: String
                    do {
                        try FileManager.default.createDirectory(at: self.appSupportURL, withIntermediateDirectories: true)
                        switch result {
                        case .quota(let body):
                            let value: [String: Any]
                            if site == .openAI {
                                guard let filtered = openAICreditSnapshot(body) else { throw ClaudeDesktopError.invalidData }
                                value = filtered
                            } else if site == .claudeConsole {
                                guard let filtered = consoleCreditSnapshot(body) else { throw ClaudeDesktopError.invalidData }
                                value = filtered
                            } else {
                                guard body["status"] as? String == "ok", body["updated_at"] is NSNumber,
                                      let normalized = providerQuotas(body),
                                      normalized.fiveHour.usedPercent != nil || normalized.weekly.usedPercent != nil else { throw ClaudeDesktopError.invalidData }
                                value = body
                            }
                            try self.writePrivate(String(decoding: JSONSerialization.data(withJSONObject: value), as: UTF8.self), to: cache)
                            if site == .gemini { try? FileManager.default.removeItem(at: self.appSupportURL.appendingPathComponent("chrome-gemini-cookies.bookmark")) }
                            if site == .claudeConsole { try? FileManager.default.removeItem(at: chromeConsoleBookmarkURL) }
                            detail = site == .gemini ? "Quotas synchronisés" : "Crédits synchronisés. Vous pouvez fermer cette fenêtre."
                        case .signIn:
                            if site == .gemini {
                                try self.writePrivate(#"{"status":"unavailable","error_reason":"authentication_required"}"#, to: cache)
                            } else { self.markReadingStale(cache) }
                            detail = "Connexion requise"
                        case .unavailable(let reason):
                            self.markReadingStale(cache)
                            detail = reason
                        }
                    } catch ClaudeDesktopError.invalidData {
                        self.markReadingStale(cache)
                        detail = "La page a répondu, mais les valeurs de " + site.name + " sont incomplètes."
                    } catch { detail = "La lecture a réussi, mais son enregistrement sur le Mac a échoué." }
                    if site == .gemini { self.lastGeminiRead = (Date(), detail) }
                    self.webReaders[site]?.setStatus(detail)
                    self.loadQuotas()
                }
            } catch {
                if show { showSourceError("Le lecteur de quotas intégré est introuvable.", title: site.name) }
                return
            }
        }
        webReaders[site]?.refresh(show: show)
    }

    private func refreshClaudeDesktop(
        allowPrompt: Bool,
        completion: @escaping (Bool, String) -> Void
    ) {
        guard claudeVisible, !configuredBridgeSource.remote, allowPrompt || !claudeAuthenticationRequired else {
            completion(false, "Claude est masqué ou attend une reconnexion.")
            return
        }
        guard !refreshingClaudeDesktop else {
            completion(false, "Une actualisation Claude Desktop est déjà en cours.")
            return
        }
        refreshingClaudeDesktop = true
        if
            let credential = claudeDesktopCredential,
            credential.expiresAt > Date().addingTimeInterval(120)
        {
            fetchClaudeDesktopUsage(credential, completion: completion)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try loadClaudeDesktopCredential(allowPrompt: allowPrompt) }
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.claudeVisible, !self.configuredBridgeSource.remote else {
                    self.refreshingClaudeDesktop = false
                    completion(false, "La source ou l’affichage des quotas a changé.")
                    return
                }
                switch result {
                case .success(let credential):
                    self.claudeDesktopCredential = credential
                    if allowPrompt {
                        do {
                            try FileManager.default.createDirectory(
                                at: self.appSupportURL,
                                withIntermediateDirectories: true
                            )
                            try self.writePrivate("yes", to: self.claudeDesktopAuthorizationURL)
                        } catch {
                            self.refreshingClaudeDesktop = false
                            completion(false, error.localizedDescription)
                            return
                        }
                    }
                    self.fetchClaudeDesktopUsage(credential, completion: completion)
                case .failure(let error):
                    self.refreshingClaudeDesktop = false
                    QuotaDiagnostics.shared.capture("claude_credentials", failure: QuotaDiagnostics.failure(error), remote: false)
                    self.requireClaudeAuthentication()
                    completion(false, error.localizedDescription)
                }
            }
        }
    }

    private func fetchClaudeDesktopUsage(
        _ credential: ClaudeDesktopCredential,
        retryAttempt: Int = 0,
        completion: @escaping (Bool, String) -> Void
    ) {
        guard claudeVisible, !configuredBridgeSource.remote else {
            refreshingClaudeDesktop = false
            completion(false, "La source ou l’affichage des quotas a changé.")
            return
        }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-code/2.1.69", forHTTPHeaderField: "User-Agent")
        quotaSession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.claudeVisible, !self.configuredBridgeSource.remote else {
                    self.refreshingClaudeDesktop = false
                    completion(false, "La source ou l’affichage des quotas a changé.")
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard
                    error == nil,
                    200...299 ~= status,
                    let data,
                    let initialValue = claudeDesktopQuotaSnapshot(from: data)
                else {
                    if let delay = quotaRetryDelay(error: error, attempt: retryAttempt) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let self else { return }
                            guard !self.configuredBridgeSource.remote else {
                                self.refreshingClaudeDesktop = false
                                completion(false, "La source des quotas a changé.")
                                return
                            }
                            self.fetchClaudeDesktopUsage(credential, retryAttempt: retryAttempt + 1, completion: completion)
                        }
                        return
                    }
                    self.refreshingClaudeDesktop = false
                    QuotaDiagnostics.shared.capture("claude_usage",
                        failure: QuotaDiagnostics.failure(error, status: (200...299 ~= status) || status == 0 ? nil : status), remote: false)
                    if status == 401 || status == 403 { self.requireClaudeAuthentication() }
                    self.claudeConnected = false
                    self.setStatus(provider: "claude", text: self.claudeAuthenticationRequired ? "connexion requise" : "lecture impossible")
                    self.renderStatusTitle()
                    let failure = status > 0
                        ? ClaudeDesktopError.http(status).localizedDescription
                        : (error?.localizedDescription ?? ClaudeDesktopError.invalidData.localizedDescription)
                    completion(false, failure)
                    return
                }

                let save: ([String: Any]) -> Void = { value in
                    self.refreshingClaudeDesktop = false
                    guard self.claudeVisible, !self.configuredBridgeSource.remote else {
                        completion(false, "La source ou l’affichage des quotas a changé.")
                        return
                    }
                    do {
                        let output = try JSONSerialization.data(withJSONObject: value)
                        try FileManager.default.createDirectory(
                            at: self.appSupportURL,
                            withIntermediateDirectories: true
                        )
                        try output.write(to: self.claudeDesktopQuotaURL, options: .atomic)
                        try FileManager.default.setAttributes(
                            [.posixPermissions: 0o600],
                            ofItemAtPath: self.claudeDesktopQuotaURL.path
                        )
                        if self.claudeAuthenticationRequired { try FileManager.default.removeItem(at: self.claudeAuthenticationURL) }
                        self.autoPrompted.remove("claude-authentication")
                        self.claudeConnected = true
                        self.claudeStatus.title = "Claude : Claude Desktop connecté"
                        self.claudeActionItem.title = "Reconnecter Claude Desktop…"
                        self.renderStatusTitle()
                        completion(true, "")
                    } catch {
                        QuotaDiagnostics.shared.capture("claude_cache_write", failure: QuotaDiagnostics.failure(error), remote: false)
                        completion(false, error.localizedDescription)
                    }
                }

                let finish: ([String: Any]) -> Void = { value in
                    guard self.claudeVisible, !self.configuredBridgeSource.remote else {
                        self.refreshingClaudeDesktop = false
                        completion(false, "La source ou l’affichage des quotas a changé.")
                        return
                    }
                    guard let organization = credential.organization,
                          let cookie = credential.sessionKey, !cookie.isEmpty,
                          cookie.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 59 }) else {
                        save(value)
                        return
                    }
                    // OAuth usage excludes reset offers by surface; read the Desktop account's settings.
                    let url = URL(string: "https://claude.ai/api/organizations/\(organization)/usage?cedar_ember=1&skip_spend=1")!
                    var resetRequest = URLRequest(url: url, timeoutInterval: 20)
                    resetRequest.setValue("application/json", forHTTPHeaderField: "Accept")
                    resetRequest.setValue("sessionKey=\(cookie)", forHTTPHeaderField: "Cookie")
                    resetRequest.setValue("desktop_app", forHTTPHeaderField: "anthropic-client-platform")
                    claudeResetSession.dataTask(with: resetRequest) { resetData, resetResponse, _ in
                        var updated = value
                        if (resetResponse as? HTTPURLResponse)?.statusCode == 200, let resetData {
                            updated["cedar_ember"] = claudeResetBank(from: resetData)
                        }
                        let snapshot = updated
                        DispatchQueue.main.async { save(snapshot) }
                    }.resume()
                }

                guard initialValue["plan"] == nil else {
                    finish(initialValue)
                    return
                }
                var profileRequest = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/profile")!, timeoutInterval: 20)
                profileRequest.setValue("application/json", forHTTPHeaderField: "Accept")
                profileRequest.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
                profileRequest.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
                profileRequest.setValue("claude-cli (external, cli)", forHTTPHeaderField: "User-Agent")
                quotaSession.dataTask(with: profileRequest) { profileData, profileResponse, _ in
                    let profileStatus = (profileResponse as? HTTPURLResponse)?.statusCode ?? 0
                    let plan = profileData
                        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                        .flatMap(claudePlanName)
                    DispatchQueue.main.async {
                        let value = claudeDesktopQuotaSnapshot(from: data, plan: profileStatus == 200 ? plan : nil)
                            ?? initialValue
                        finish(value)
                    }
                }.resume()
            }
        }.resume()
    }

    private func triggerRefresh(retryAttempt: Int = 0) {
        guard let request = bridgeRequest(path: "/v1/refresh", method: "POST") else {
            refreshItem.title = "Pont indisponible"
            setRefreshAnimation(false)
            return
        }
        refreshItem.title = "Actualisation en cours…"
        let remote = configuredBridgeSource.remote
        let sourceURL = configuredBridgeSource.url
        quotaSession.dataTask(with: request) { [weak self] _, response, error in
            let ok = (response as? HTTPURLResponse)?.statusCode == 202
            DispatchQueue.main.async {
                guard let self, self.configuredBridgeSource.url == sourceURL else { return }
                if !ok {
                    if let delay = quotaRetryDelay(error: error, attempt: retryAttempt) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard self?.configuredBridgeSource.url == sourceURL else { return }
                            self?.triggerRefresh(retryAttempt: retryAttempt + 1)
                        }
                        return
                    }
                    QuotaDiagnostics.shared.capture("bridge_refresh",
                        failure: QuotaDiagnostics.failure(error, status: (response as? HTTPURLResponse)?.statusCode), remote: remote)
                }
                self.refreshItem.title = ok ? "Actualisation lancée ✓" : "Pont indisponible"
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    self.refreshItem.title = "Actualiser les quotas"
                    self.setRefreshAnimation(false)
                    self.loadQuotas()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                    self.loadQuotas()
                }
            }
        }.resume()
    }
}

@main
private struct QuotaMenu {
    static func main() {
        if CommandLine.arguments.contains("--diagnostics-test") {
            QuotaDiagnostics.shared.capture("diagnostic_smoke_test", failure: "synthetic", remote: false)
            RunLoop.current.run(until: Date().addingTimeInterval(12))
            print("Diagnostic test completed; verify reception in GlitchTip.")
            return
        }
        if CommandLine.arguments.contains("--self-test") {
            precondition(WebQuotaSite.gemini.isQuotaPage(URL(string: "https://gemini.google.com/u/2/usage")))
            precondition(!WebQuotaSite.gemini.isQuotaPage(URL(string: "https://accounts.google.com/usage")))
            precondition(!WebQuotaSite.gemini.isQuotaPage(URL(string: "https://gemini.google.com:8443/usage")))
            precondition(!WebQuotaSite.openAI.isQuotaPage(URL(string: "https://platform.openai.com/login")))
            precondition(WebQuotaSite.claudeConsole.isQuotaPage(WebQuotaSite.claudeConsole.page))
            precondition(WebQuotaSite.claudeConsole.isQuotaPage(URL(string: "https://platform.claude.com/settings/billing")))
            precondition(WebQuotaSite.claudeConsole.isQuotaPage(URL(string: "https://platform.claude.com/spending/billing/")))
            precondition(!WebQuotaSite.claudeConsole.isQuotaPage(URL(string: "https://platform.claude.com/spending/billing/history")))
            precondition(!WebQuotaSite.claudeConsole.isQuotaPage(URL(string: "https://claude.ai/spending/billing")))
            precondition(WebQuotaSite.openAI.cacheName == "openai-api-credits.json")
            precondition(WebQuotaSite.claudeConsole.cacheName == "claude-console-credits.json")
            precondition(WebQuotaSite.gemini.cacheName == "gemini-quotas.json")
            let codexApp = FileManager.default.temporaryDirectory.appendingPathComponent("quota-codex-\(UUID().uuidString)/ChatGPT.app")
            defer { try? FileManager.default.removeItem(at: codexApp.deletingLastPathComponent()) }
            let legacyCodex = codexApp.appendingPathComponent("Contents/Resources/codex")
            let currentCodex = codexApp.appendingPathComponent("Contents/Resources/codex-cli/bin/codex")
            try! FileManager.default.createDirectory(at: currentCodex.deletingLastPathComponent(), withIntermediateDirectories: true)
            precondition(bundledCodexExecutable(in: codexApp) == nil)
            for command in [legacyCodex, currentCodex] {
                try! Data("#!/bin/sh\nexit 0\n".utf8).write(to: command)
                try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
                precondition(bundledCodexExecutable(in: codexApp) == command.path)
            }
            try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: currentCodex.path)
            precondition(bundledCodexExecutable(in: codexApp) == legacyCodex.path)
            precondition(apiToken("  existing-api-key-1234\n") == "existing-api-key-1234")
            for invalid in ["", "too-short", "api key with spaces", "api-key-with-é-1234", "api-key\nwith-newline-1234", String(repeating: "a", count: 257)] {
                precondition(apiToken(invalid) == nil)
            }
            precondition(quotaRetryDelay(error: URLError(.cannotConnectToHost), attempt: 0) == 5)
            precondition(quotaRetryDelay(error: URLError(.notConnectedToInternet), attempt: 1) == 10)
            precondition(quotaRetryDelay(error: URLError(.timedOut), attempt: 2) == nil)
            precondition(quotaRetryDelay(error: URLError(.userAuthenticationRequired), attempt: 0) == nil)
            precondition(quotaRetryDelay(error: nil, attempt: 0) == nil)
            let sensitiveError = NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [
                NSLocalizedDescriptionKey: "Bearer test-secret user@example.test /Users/private",
                NSURLErrorFailingURLStringErrorKey: "http://private-host/?token=test-secret",
            ])
            let diagnostic = QuotaDiagnostics.shared.event("bridge_read",
                failure: QuotaDiagnostics.failure(sensitiveError), remote: true, age: 1000)
            let diagnosticJSON = String(data: try! JSONSerialization.data(withJSONObject: diagnostic), encoding: .utf8)!
            precondition(!["test-secret", "user@example", "/Users/private", "private-host"].contains { diagnosticJSON.contains($0) })
            precondition(QuotaDiagnostics.failure(ClaudeDesktopError.noAccount) == "credential_missing_or_expired")
            precondition(QuotaDiagnostics.failure(nil, status: 401) == "http_401")
            for (status, reason) in [(401, "authentication_required"), (403, "authentication_required"),
                                     (429, "rate_limited"), (503, "service_unavailable"),
                                     (400, "invalid_request"), (405, "unsupported_operation"), (418, "unknown")] {
                let context = QuotaDiagnostics.providerFailure("claude_usage", failure: "http_\(status)")!
                precondition(context["http_status"] as? Int == status && context["reason"] as? String == reason)
                precondition(context["rpc_error_code"] == nil && context["rpc_method"] == nil)
            }
            for malformed in ["http_99", "http_600", "http_true", "http_401 Bearer test-secret",
                              "http_401\nuser@example.test", "http_４０１", "http_000401"] {
                precondition(QuotaDiagnostics.providerFailure("claude_usage", failure: malformed) == nil)
            }
            precondition(QuotaDiagnostics.providerFailure("bridge_read", failure: "http_401") == nil)
            let providerEvent = QuotaDiagnostics.shared.event("claude_usage", failure: "http_429", remote: false)
            precondition((providerEvent["contexts"] as? [String: Any])?["provider_failure"] != nil)
            let staleData = Data(#"{"server_time":2000,"refresh":{"active":true,"started_at":1800,"completed_at":900},"display":{"claude":false},"providers":{"codex":{"status":"stale","updated_at":900},"claude":{"status":"error"}}}"#.utf8)
            precondition(quotaFreshnessFailures(staleData).map(\.operation) == ["refresh_stalled", "refresh_overdue", "codex_quotas_stale"])
            precondition(quotaFreshnessFailures(Data(#"{"server_time":2000,"refresh":{"completed_at":1990},"providers":{"codex":{"status":"ok","updated_at":1990}}}"#.utf8)).isEmpty)
            precondition(quotaFreshnessFailures(Data(#"{"server_time":2000,"providers":{"codex":{"status":"stale","updated_at":1640}}}"#.utf8)).isEmpty)
            precondition(quotaFreshnessFailures(Data(#"{"server_time":2000,"providers":{"codex":{"status":"stale","updated_at":1000}}}"#.utf8)).map(\.operation) == ["codex_quotas_stale"])
            precondition(quotaFreshnessFailures(Data(#"{"server_time":2000,"providers":{"claude":{"status":"error"}}}"#.utf8)).map(\.operation) == ["claude_quotas_stale"])
            precondition(quotaFreshnessFailures(Data(#"{"server_time":2000,"providers":{"claude":{"status":"error","error_reason":"authentication_required"}}}"#.utf8)).isEmpty)
            precondition(providerQuotas(["status": "stale", "error_reason": "authentication_required"])?.authenticationRequired == true)
            precondition(providerQuotas(["status": "ok"])?.authenticationRequired == false)
            precondition(quotaFreshnessFailures(Data("invalid".utf8)).isEmpty)
            var trackingTimerFired = false
            let trackingTimer = quotaTimer(interval: 0.01) { _ in trackingTimerFired = true }
            let trackingDeadline = Date().addingTimeInterval(0.15)
            while !trackingTimerFired && Date() < trackingDeadline {
                RunLoop.main.run(mode: .eventTracking, before: trackingDeadline)
            }
            trackingTimer.invalidate()
            guard trackingTimerFired else { exit(1) }
            let claudeGood = claudeState(from: CommandResult(
                status: 0,
                output: #"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}"#
            )).connected
            let claudeWrongMode = claudeState(from: CommandResult(
                status: 0,
                output: #"{"loggedIn":true,"authMethod":"console"}"#
            )).connected
            let codexGood = codexState(from: CommandResult(status: 0, output: "Logged in using ChatGPT")).connected
            let codexWrongMode = codexState(from: CommandResult(status: 0, output: "Logged in using an API key")).connected
            let sample = #"{"api":{"status":"online","address":"192.168.1.252:8788"},"display":{"codex":true,"claude":false},"refresh":{"completed_at":1785776996},"providers":{"codex":{"status":"ok","plan":"Pro 200","five_hour":{"used_percent":null,"resets_at":null},"weekly":{"used_percent":7,"resets_at":1786172449},"fable_weekly":{"used_percent":null,"resets_at":null},"banked_resets":{"available_count":2,"expirations":[{"expires_at":1791173954},{"expires_at":1791080428}]},"credits":{"balance":12345.67,"unlimited":false}},"claude":{"status":"ok","plan":"Ultra","five_hour":{"used_percent":0,"resets_at":null},"weekly":{"used_percent":15,"resets_at":1785859200},"fable_weekly":{"used_percent":28,"resets_at":1785859200},"banked_resets":{"available_count":2,"expirations":[{"expires_at":1792684800},{"expires_at":1791080428}]},"credits":{"status":"ok","purchased":0,"monthly":199.18,"monthly_granted":200,"promotional":0,"expires_at":1795651200,"organization_id":"00000000-0000-4000-8000-000000000001"}}}}"#
            let quotas = quotaSnapshot(from: Data(sample.utf8))
            precondition(creditLines(quotas?.codex, codex: true).first?.contains("12") == true)
            precondition(creditLines(quotas?.claude, codex: false).last == "UTILISÉ : 0.82$ / 200.00$ (USD) - exp. 26/11")
            precondition(creditLines(nil, codex: false).allSatisfy { $0.contains("—") })
            var creditProvider = quotas!.claude
            for (remaining, used) in [(199.18, "0.82$"), (200.0, "0.00$"), (0.0, "200.00$")] {
                creditProvider.credits?["monthly"] = remaining
                precondition(creditLines(creditProvider, codex: false).last == "UTILISÉ : \(used) / 200.00$ (USD) - exp. 26/11")
            }
            for missing: Any in [NSNull(), -1, 201, true, "199.18", Double.nan, Double.infinity] {
                creditProvider.credits?["monthly"] = missing
                precondition(creditLines(creditProvider, codex: false).last == "UTILISÉ : — / 200.00$ (USD) - exp. 26/11")
            }
            creditProvider.credits = ["monthly": 199.18]
            precondition(creditLines(creditProvider, codex: false).last == "MENSUEL RESTANT : 199.18$ (USD)")
            creditProvider.credits = ["status": "stale", "purchased": 0, "monthly": 0,
                                      "monthly_granted": 200, "promotional": 5, "expires_at": 1795651200]
            precondition(creditLines(creditProvider, codex: false).first == "≈ API ACHETÉS : 0.00$ (USD) · PROMO 5.00$")
            let monthlyCreditLine = creditLines(creditProvider, codex: false).last!
            precondition(monthlyCreditLine == "≈ UTILISÉ : 200.00$ / 200.00$ (USD) - exp. 26/11")
            precondition((monthlyCreditLine as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)]).width <= 280)
            var apiProvider = quotas!.codex
            let codexCreditLine = creditLines(apiProvider, codex: true).first
            precondition(creditLines(apiProvider, codex: true).last == "API : — (USD)")
            apiProvider.apiCredits = ["currency": "USD", "monthly": 96, "monthly_granted": 96, "expires_at": 1795965002]
            for (remaining, used) in [(96.0, "0.00$"), (95.18, "0.82$"), (0.0, "96.00$")] {
                apiProvider.apiCredits?["monthly"] = remaining
                precondition(creditLines(apiProvider, codex: true).last == "API : \(used) / 96.00$ (USD) - exp. 29/11")
                precondition(creditLines(apiProvider, codex: true).first == codexCreditLine)
            }
            for missing: Any in [NSNull(), -1, 97, true, "96", Double.nan, Double.infinity] {
                apiProvider.apiCredits?["monthly"] = missing
                precondition(creditLines(apiProvider, codex: true).last == "API : — / 96.00$ (USD) - exp. 29/11")
            }
            apiProvider.apiCredits = ["currency": "USD", "status": "stale", "monthly": 0, "monthly_granted": 500, "expires_at": 1795965002]
            let apiLine = creditLines(apiProvider, codex: true).last!
            precondition(apiLine == "≈ API : 500.00$ / 500.00$ (USD) - exp. 29/11")
            precondition((apiLine as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)]).width <= 280)
            apiProvider.apiCredits?["currency"] = "CAD"
            precondition(creditLines(apiProvider, codex: true).last == "API : — (USD)")
            let apiGrant: [String: Any] = ["id": "chatgpt_api_credits_promo_test", "grant_amount": 96,
                "used_amount": 0, "effective_at": 1794685271.079104, "expires_at": 1795965002,
                "is_scheduled": false, "is_held_for_prepaid_transition": false, "private": "test-secret"]
            let apiBody: [String: Any] = ["organization_id": "org-test", "grants": [apiGrant, ["id": "purchased"]], "token": "test-secret"]
            let apiSnapshot = openAICreditSnapshot(apiBody, now: 1794900000)!
            precondition((apiSnapshot["grants"] as? [[String: Any]])?.count == 1)
            precondition(!String(decoding: try! JSONSerialization.data(withJSONObject: apiSnapshot), as: UTF8.self).contains("test-secret"))
            var exhausted = apiGrant
            exhausted["expires_at"] = NSNull()
            exhausted["used_amount"] = exhausted["grant_amount"]
            let mixed = openAICreditSnapshot(["organization_id": "org-test", "grants": [apiGrant, exhausted]])
            precondition((mixed?["grants"] as? [[String: Any]])?.count == 1)
            exhausted["used_amount"] = 1
            precondition(openAICreditSnapshot(["organization_id": "org-test", "grants": [exhausted]]) == nil)
            precondition(openAICreditSnapshot(["organization_id": "org-test", "grants": []]) != nil)
            precondition(openAICreditSnapshot(["organization_id": "bad", "grants": [apiGrant]]) == nil)
            for field in ["grant_amount", "used_amount", "effective_at", "expires_at"] {
                for bad: Any in [true, -1, "96", Double.infinity, Double.nan, 1e15] {
                    var invalid = apiGrant
                    invalid[field] = bad
                    precondition(openAICreditSnapshot(["organization_id": "org-test", "grants": [invalid]]) == nil)
                }
            }
            for (field, bad): (String, Any) in [("used_amount", 97), ("expires_at", 1794685271), ("is_scheduled", 0), ("is_held_for_prepaid_transition", "false")] {
                var invalid = apiGrant
                invalid[field] = bad
                precondition(openAICreditSnapshot(["organization_id": "org-test", "grants": [invalid]]) == nil)
            }
            precondition(providerQuotas(["api_credits": ["currency": "USD", "monthly": 96]])?.apiCredits?["monthly"] as? Int == 96)
            let quotaUsage: [String: Any] = ["data": ["viewer": ["rpcs": ["getUsageInfo": ["subscriptionTier": "TIER1", "pools": [
                ["poolType": "GXU_FIVE_HOURLY", "percentageUsed": 0], ["poolType": "GXU_WEEKLY", "percentageUsed": 0.0346205]
            ]]]]]]
            let quotaChunk = String(decoding: try! JSONSerialization.data(withJSONObject: [quotaUsage]), as: UTF8.self)
            let quotaEnvelope = String(decoding: try! JSONSerialization.data(withJSONObject: ["events": [["id": "usage:0", "kind": "chunk", "chunk": quotaChunk]]]), as: UTF8.self)
            let geminiSample = try! parseWebQuota("parseGeminiUsage", arguments: ["<script data-bg3-relay-preload>\(quotaEnvelope)</script>", 1000])
            precondition((geminiSample["weekly"] as? [String: Any])?["used_percent"] as? Int == 3)
            precondition((geminiSample["five_hour"] as? [String: Any])?["used_percent"] as? Int == 0)
            let grokSample = try! parseWebQuota("parseGrokUsage", arguments: [["fast": ["remainingQueries": 30, "totalQueries": 30, "windowSizeSeconds": 86400]], ["subscriptions": []], 1000])
            precondition(grokSample["plan"] as? String == "Gratuit")
            precondition((grokSample["limits"] as? [[String: Any]])?.first?["resets_at"] is NSNull)
            let consoleBody: [String: Any] = ["organization_id": "00000000-0000-4000-8000-000000000001",
                "credits": ["currency": "USD", "amount_without_scoped_credits": 0, "sessionKey": "test-secret",
                    "promo_tranches": [["currency": "USD", "remaining_amount_minor_units": 8765,
                        "granted_amount_minor_units": 20000, "expires_at": "2026-11-26T00:00:00Z",
                        "program_id": "subscription_api_credit", "private": "test-secret"]]]]
            let consoleSnapshot = consoleCreditSnapshot(consoleBody, now: 1000)!
            precondition(chromeProfileName("Default") == "Default" && chromeProfileName("Profile 12") == "Profile 12")
            for path in ["Default/Cookies", "Profile 12/Network/Cookies"] {
                precondition(isChromeCookieURL(chromeConsoleDirectory.appendingPathComponent(path)))
            }
            for path in ["Default/History", "Profile 1/Login Data", "../Cookies", "Default/Network/Other", "Other/Cookies"] {
                precondition(!isChromeCookieURL(chromeConsoleDirectory.appendingPathComponent(path)))
            }
            for name in [nil, "../Default", "Default/..", "Profile 1\n", "Profile bad", "/tmp/Profile 1"] {
                precondition(chromeProfileName(name) == nil)
            }
            let cookieFile = FileManager.default.temporaryDirectory.appendingPathComponent("quota-cookie-test-\(UUID().uuidString)")
            do {
                defer { try? FileManager.default.removeItem(at: cookieFile) }
                var database: OpaquePointer?
                precondition(sqlite3_open(cookieFile.path, &database) == SQLITE_OK)
                defer { sqlite3_close(database) }
                let fixture = """
                CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, last_update_utc INTEGER);
                INSERT INTO cookies VALUES ('platform.claude.com','sessionKey','old-console',X'',1);
                INSERT INTO cookies VALUES ('platform.claude.com','sessionKey','console-session',X'',2);
                INSERT INTO cookies VALUES ('claude.ai','sessionKey','desktop-session',X'',3);
                INSERT INTO cookies VALUES ('other.example','sessionKey','other-secret',X'',4);
                """
                precondition(sqlite3_exec(database, fixture, nil, nil, nil) == SQLITE_OK)
                let urls = [cookieFile], hosts = ["platform.claude.com"]
                precondition(chromiumCookie("sessionKey", key: Data(), urls: urls, hosts: hosts) == "console-session")
                precondition(chromiumCookie("sessionKey", key: Data(), urls: urls, hosts: []) == nil)
                precondition(chromiumCookie("sessionKey", key: Data(), urls: urls, hosts: ["' OR 1=1--"]) == nil)
                precondition(chromiumCookie("' OR 1=1--", key: Data(), urls: urls, hosts: hosts) == nil)
            }
            precondition(consoleSnapshot["updated_at"] as? Int == 1000)
            precondition(!String(decoding: try! JSONSerialization.data(withJSONObject: consoleSnapshot), as: UTF8.self).contains("test-secret"))
            precondition(consoleCreditSnapshot(["organization_id": "bad", "credits": [:]]) == nil)
            for bad: Any in [true, -1, 0.5, "0", Double.infinity] {
                var invalid = consoleBody
                var credits = invalid["credits"] as! [String: Any]
                credits["amount_without_scoped_credits"] = bad
                invalid["credits"] = credits
                precondition(consoleCreditSnapshot(invalid) == nil)
            }
            let resetSample = #"{"cedar_ember":{"eligible":true,"event_props":{"private":"ignored"},"grants":[{"id":"offer","resets_total":2,"resets_left":1,"ends_at":"2026-10-22T16:00:00Z","paused":false,"label":"ignored"}]}}"#
            let parsedResetBank = claudeResetBank(from: Data(resetSample.utf8))
            precondition(parsedResetBank?["eligible"] as? Bool == true && parsedResetBank?["event_props"] == nil)
            precondition((parsedResetBank?["grants"] as? [[String: Any]])?.first?["resets_left"] as? Int == 1)
            precondition((parsedResetBank?["grants"] as? [[String: Any]])?.first?["label"] == nil)
            precondition(claudeResetBank(from: Data(#"{"cedar_ember":null}"#.utf8)) == nil)
            let sleep = DisplaySleep(enabled: true, startMinute: 1380, endMinute: 420, timezone: "America/Toronto")
            let sleepFields = DisplaySleepFields(schedule: sleep)
            let sleepRoundTrip = (try? JSONEncoder().encode(sleep))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) }
                .flatMap(DisplaySleep.read)
            var sleepingSample = (try? JSONSerialization.jsonObject(with: Data(sample.utf8))) as? [String: Any] ?? [:]
            sleepingSample["display"] = ["codex": true, "claude": false,
                                        "sleep": ["enabled": true, "start_minute": 1380,
                                                  "end_minute": 420, "timezone": "America/Toronto",
                                                  "tz": "EST5EDT,M3.2.0,M11.1.0"]]
            let sleepingData = try? JSONSerialization.data(withJSONObject: sleepingSample)
            let sleepingQuotas = sleepingData.flatMap(quotaSnapshot)
            func sleepFailure(_ data: Data?, status: Int = 200, error: Error? = nil,
                              expected: DisplaySleep? = nil) -> String? {
                displaySleepResponseError(data: data, response: HTTPURLResponse(
                    url: URL(string: "http://127.0.0.1:8788/v1/display")!,
                    statusCode: status, httpVersion: nil, headerFields: nil
                ), error: error, expected: expected)
            }
            let sleepResponsesValid = sleepFailure(sleepingData, expected: sleep) == nil
                && sleepFailure(Data(#"{"display":{"sleep":null}}"#.utf8)) == nil
                && sleepFailure(Data(sample.utf8))?.contains("Mettez à jour") == true
                && sleepFailure(sleepingData, error: URLError(.timedOut))?.contains("trop de temps") == true
                && sleepFailure(nil, error: URLError(.notConnectedToInternet))?.contains("connexion") == true
                && [401, 403].allSatisfy { sleepFailure(nil, status: $0)?.contains("jeton") == true }
                && [400, 422].allSatisfy { sleepFailure(nil, status: $0)?.contains("refusé l’horaire") == true }
                && [404, 500, 503].allSatisfy { sleepFailure(nil, status: $0)?.contains("HTTP \($0)") == true }
                && sleepFailure(Data("invalid JSON".utf8))?.contains("incomplète") == true
                && sleepFailure(sleepingData, expected: DisplaySleep())?.contains("pas confirmé") == true
            let desktopSample = #"{"subscription_type":"max","organization":{"rate_limit_tier":"default_claude_max_5x"},"five_hour":{"utilization":12.8,"resets_at":"2026-09-02T22:00:00Z"},"seven_day":{"utilization":39,"resets_at":"2026-09-08T04:00:00Z"},"seven_day_fable":{"utilization":81,"resets_at":"2026-09-08T04:00:00Z"}}"#
            let desktopQuotas = claudeDesktopQuotaSnapshot(from: Data(desktopSample.utf8))
            let desktopLimitsSample = #"{"limits":[{"kind":"weekly_scoped","percent":65,"resets_at":"2026-09-08T16:00:00Z","scope":{"model":{"display_name":"Fable"}}}]}"#
            let desktopLimitsQuotas = claudeDesktopQuotaSnapshot(from: Data(desktopLimitsSample.utf8))
            let upgradedPlan = claudePlanName(from: ["organization": [
                "organization_type": "claude_max", "rate_limit_tier": "default_claude_max_20x",
            ]])
            precondition(claudePlanName(from: ["subscription_type": "ultra"]) == "Ultra")
            precondition(claudePlanName(from: ["organization": ["subscription_type": "ULTRA"]]) == "Ultra")
            precondition(claudePlanName(from: ["subscription_type": "max"]) == "Max")
            let upgradedQuotas = claudeDesktopQuotaSnapshot(from: Data(desktopLimitsSample.utf8), plan: upgradedPlan)
            let bridgeTestRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let bridgeTestSource = bridgeTestRoot.appendingPathComponent("source.py")
            let bridgeTestDestination = bridgeTestRoot.appendingPathComponent("destination.py")
            let expectedBridge = Data("new bridge".utf8)
            try? FileManager.default.createDirectory(at: bridgeTestRoot, withIntermediateDirectories: true)
            try? expectedBridge.write(to: bridgeTestSource)
            try? Data("old bridge".utf8).write(to: bridgeTestDestination)
            let bridgeUpdated = updateInstalledBridge(from: bridgeTestSource, to: bridgeTestDestination)
                && (try? Data(contentsOf: bridgeTestDestination)) == expectedBridge
            let bridgePaths = [
                "/Users/test/.local/share/quota-display/quota_bridge.py",
                "/Users/test/Library/Application Support/Quota Display/quota_bridge.py",
                "/Applications/Quota Display.app/Contents/Resources/quota_bridge.py",
            ]
            let installedBridgePathsFound = bridgePaths.allSatisfy { path in
                let agent = try? PropertyListSerialization.data(
                    fromPropertyList: ["ProgramArguments": ["/usr/bin/python3", path, "--token-file", "/tmp/token"]],
                    format: .xml, options: 0
                )
                return installedBridgeURL(in: agent)?.path == path
            }
            try? FileManager.default.removeItem(at: bridgeTestRoot)
            let editMenu = applicationMenu().items.first?.submenu
            let organization = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
            let credential = bestClaudeDesktopCredential(
                in: [
                    "9d1c250a-e61b-44d9-88ed-5944d1962f5e:\(organization):https://api.anthropic.com:user:profile user:inference": [
                        "token": "test-token", "expiresAt": 2_000_000,
                    ],
                ],
                organization: organization,
                now: Date(timeIntervalSince1970: 1_000)
            )
            let autoLaunchOn = autoLaunchEnabled(from: CommandResult(status: 0, output: "disabled services = {}"), label: "test")
            let autoLaunchOff = autoLaunchEnabled(from: CommandResult(status: 0, output: "\"test\" => disabled"), label: "test")
            let parsedLaunchPID = launchdPID(from: "state = running\n\tpid = 4321\n")
            let hourlyReset = resetCountdown(QuotaWindow(usedPercent: 60, resetsAt: 19_000), now: 10_000)
            let weeklyReset = resetCountdown(QuotaWindow(usedPercent: 40, resetsAt: 450_640), now: 10_000)
            let expectedHalf = expectedRemainingPercent(
                QuotaWindow(usedPercent: 60, resetsAt: 19_000),
                durationSeconds: 18_000,
                now: 10_000
            )
            let localBridge = bridgeBaseURL(from: nil)
            let remoteBridge = bridgeBaseURL(from: "192.168.1.20:8788")
            let singleProvider = dashboardPanelRects(
                in: NSRect(x: 0, y: 0, width: 624, height: 238),
                showCodex: true,
                showClaude: false
            )
            let bothProviders = dashboardPanelRects(
                in: NSRect(x: 0, y: 0, width: 624, height: 238),
                showCodex: true,
                showClaude: true
            )
            let dashboardView = QuotaDashboardView(frame: NSRect(x: 0, y: 0, width: 640, height: 250))
            let dashboardHost = NSView(frame: dashboardView.frame)
            dashboardHost.addSubview(dashboardView)
            let statusView = CompactStatusView(frame: NSRect(x: 0, y: 0, width: 90, height: 22))
            statusView.snapshot = quotas
            statusView.bridgeOnline = true
            MenuController.testStatusPreferences(snapshot: quotas)
            precondition(statusIconSize == 16)
            precondition(StatusLimit.selected(["weekly", "fiveHour", "weekly", "fableWeekly", "invalid"], codex: true) == [.fiveHour, .weekly])
            precondition(StatusLimit.selected([], codex: false) == [.weekly])
            for width: CGFloat in [300, 608] {
                let rect = NSRect(x: 16, y: 14, width: width, height: 158)
                for used in [nil, 0, 100] as [Int?] {
                    let cells = dashboardQuotaRects(in: rect, fiveHour: QuotaWindow(usedPercent: used, resetsAt: nil))
                    if used == nil {
                        precondition(cells.fiveHour == nil)
                        precondition(cells.weekly == NSRect(x: 26, y: 52, width: width - 20, height: 78))
                    } else {
                        precondition(cells.fiveHour == NSRect(x: 26, y: 52, width: (width - 28) / 2, height: 78))
                        precondition(cells.weekly == NSRect(x: 34 + (width - 28) / 2, y: 52, width: (width - 28) / 2, height: 78))
                    }
                }
            }
            precondition(statusView.percentageText(codex: true) == "93%")
            precondition(statusView.percentageText(codex: false) == "100/85%")
            precondition(!statusView.accessibilitySummary.contains("Codex — Limite 5 h"))
            precondition(statusView.accessibilitySummary.contains("Claude — Limite 5 h : 100%"))
            for codexMask in 1..<4 {
                for claudeMask in 1..<8 {
                    statusView.codexLimits = StatusLimit.allCases.enumerated().compactMap { index, limit in
                        index < 2 && codexMask & (1 << index) != 0 ? limit : nil
                    }
                    statusView.claudeLimits = StatusLimit.allCases.enumerated().compactMap { index, limit in
                        claudeMask & (1 << index) != 0 ? limit : nil
                    }
                    for codex in [true, false] {
                        let expected = (codex ? [.weekly] : statusView.claudeLimits)
                            .map { compactRemainingText($0.window(in: codex ? quotas?.codex : quotas?.claude), percent: false) }
                            .joined(separator: "/") + "%"
                        precondition(statusView.percentageText(codex: codex) == expected)
                        let width = (expected as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)]).width
                        precondition(statusView.contentWidth >= ceil(width) + 2 * (statusIconSize + 2) + 6)
                    }
                }
            }
            statusView.codexLimits = [.fiveHour, .weekly]
            statusView.claudeLimits = [.fiveHour, .weekly]
            let renderingItem = NSStatusBar.system.statusItem(withLength: statusView.contentWidth)
            renderingItem.button?.addSubview(statusView)
            defer { NSStatusBar.system.removeStatusItem(renderingItem) }
            var statusSnapshots: [Data] = []
            let snapshotDirectory = CommandLine.arguments.firstIndex(of: "--status-snapshots")
                .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
            for dark in [false, true] {
                statusView.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                for (name, codex, claude) in [("both", true, true), ("codex", true, false), ("claude", false, true), ("fable", false, true), ("all", true, true), ("claude-all", false, true)] {
                    statusView.claudeLimits = name == "fable" ? [.fableWeekly] : (name == "all" || name == "claude-all") ? StatusLimit.allCases : [.fiveHour, .weekly]
                    statusView.showCodex = codex
                    statusView.showClaude = claude
                    statusView.showIcons = true
                    if codex != claude {
                        let font = NSFont.menuBarFont(ofSize: 0)
                        let width = (statusView.percentageText(codex: codex) as NSString).size(withAttributes: [.font: font]).width
                        precondition(statusView.contentWidth == ceil(width) + statusIconSize + 2)
                    }
                    let iconsWidth = statusView.contentWidth
                    for icons in [true, false] {
                        statusView.showIcons = icons
                        precondition(statusView.contentWidth > 0 && statusView.contentWidth < 120)
                        precondition(icons || iconsWidth - statusView.contentWidth == (codex && claude ? 2 * (statusIconSize + 2) + 6 : statusIconSize + 2))
                        renderingItem.length = statusView.contentWidth
                        statusView.setFrameSize(NSSize(width: statusView.contentWidth, height: 22))
                        // Exercise AppKit's live status-item replicas as well as offscreen bitmaps.
                        for _ in 0..<(CommandLine.arguments.contains("--status-stress-test") ? 100 : 1) {
                            statusView.needsDisplay = true
                            statusView.displayIfNeeded()
                            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                        }
                        guard let bitmap = statusView.bitmapImageRepForCachingDisplay(in: statusView.bounds) else { exit(1) }
                        statusView.cacheDisplay(in: statusView.bounds, to: bitmap)
                        for y in 0..<bitmap.pixelsHigh {
                            for x in 0..<bitmap.pixelsWide {
                                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.01 else { continue }
                                precondition(abs(color.redComponent - color.greenComponent) < 0.01 && abs(color.greenComponent - color.blueComponent) < 0.01,
                                             "The menu bar must remain monochrome")
                            }
                        }
                        guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
                        statusSnapshots.append(png)
                        if let directory = snapshotDirectory {
                            let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name)-\(icons ? "icons" : "text")-\(dark ? "dark" : "light").png")
                            do { try png.write(to: url) } catch { exit(1) }
                        }
                    }
                }
            }
            let bundledStatusIcons = Bundle.main.bundleURL.pathExtension != "app" || ["CodexStatusIcon", "ClaudeStatusIcon"].allSatisfy { name in
                guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
                      let data = try? Data(contentsOf: url),
                      let image = NSBitmapImageRep(data: data), image.hasAlpha,
                      let corner = image.colorAt(x: 0, y: 0) else { return false }
                return corner.alphaComponent == 0
            }
            let providerGlyphsPresent = "CODEXCLAUDE".allSatisfy { miniScreenGlyphs[$0]?.count == 5 }
            let footerGlyphsPresent = "Dernière actualisation : 08:15 API [Mac.local:8788] En ligne Hors ligne —".allSatisfy {
                miniScreenGlyphs[$0]?.count == 5
            }
            let providerIconsAnimate = [true, false].allSatisfy { codex in
                let frames = (0...2).map {
                    miniScreenProviderIcon(codex: codex, frame: $0, color: .white, background: .black).tiffRepresentation
                }
                return frames[0] != nil && frames[1] != nil && frames[0] != frames[1] && frames[0] == frames[2]
            }
            dashboardView.snapshot = quotas
            dashboardView.showClaude = false
            precondition(!(dashboardView.accessibilityValue() as? String ?? "").contains("5 heures"))
            dashboardView.showClaude = true
            precondition((dashboardView.accessibilityValue() as? String ?? "").contains("5 heures 100%"))
            precondition(quotas?.codex.bankedResetExpirations == [1791080428, 1791173954])
            precondition(quotas?.claude.bankedResets == 2 && quotas?.claude.bankedResetExpirations == [1791080428, 1792684800])
            let resetRows = bankedResetRows(quotas?.codex, now: 1791080428 - 9000)
            precondition(resetRows.count == 2 && resetRows[0].contains(dateText(1791080428)) && resetRows[0].hasSuffix("Dans 2h 30m"))
            precondition(bankedResetRows(quotas?.codex, now: 1791080428)[0].hasSuffix("Expiré"))
            precondition(bankedResetRows(nil) == ["Resets en banque non disponibles"])
            precondition(bankedResetRows(providerQuotas(["banked_resets": ["available_count": 0]])) == ["Aucun reset en banque"])
            precondition(bankedResetRows(providerQuotas(["banked_resets": ["available_count": 2]])) == ["Dates d’expiration non fournies"])
            precondition(providerQuotas(["banked_resets": ["expirations": [["expires_at": NSNull()], ["expires_at": -1], ["expires_at": "invalid"], ["expires_at": 42]]]])?.bankedResetExpirations == [42])
            for (codex, claude) in [(true, true), (true, false), (false, true)] {
                dashboardView.showCodex = codex
                dashboardView.showClaude = claude
                precondition(dashboardView.bankedResetsButton.isHidden == !codex)
                precondition(dashboardView.claudeResetsButton.isHidden == !claude)
                if claude {
                    let point = NSPoint(x: codex ? 400 : 50, y: 30)
                    precondition(dashboardHost.hitTest(dashboardView.convert(point, to: dashboardHost)) === dashboardView.claudeResetsButton)
                    dashboardView.claudeResetsButton.performClick(nil)
                    precondition(dashboardView.bankedResetProvider == "claude")
                    precondition(dashboardView.claudeResetsButton.isHidden && !dashboardView.bankedResetsButton.isHidden)
                    dashboardView.snapshot = quotas
                    precondition(dashboardView.bankedResetProvider == "claude")
                    dashboardView.bankedResetsButton.performClick(nil)
                    precondition(!dashboardView.showingBankedResets)
                }
                guard codex else { continue }
                precondition(dashboardHost.hitTest(dashboardView.convert(NSPoint(x: 50, y: 30), to: dashboardHost)) === dashboardView.bankedResetsButton)
                precondition(dashboardHost.hitTest(dashboardView.convert(NSPoint(x: 605, y: 192), to: dashboardHost)) === dashboardView.refreshButton)
                dashboardView.bankedResetsButton.performClick(nil)
                precondition(dashboardView.showingBankedResets)
                precondition(dashboardView.bankedResetsButton.frame == dashboardView.bounds)
                for point in [NSPoint(x: 4, y: 4), NSPoint(x: 80, y: 90), NSPoint(x: 250, y: 80), NSPoint(x: 600, y: 160), NSPoint(x: 605, y: 192), NSPoint(x: 40, y: 225)] {
                    let button = dashboardHost.hitTest(dashboardView.convert(point, to: dashboardHost)) as? NSButton
                    precondition(button === dashboardView.bankedResetsButton)
                    button?.performClick(nil)
                    precondition(!dashboardView.showingBankedResets)
                    dashboardView.bankedResetsButton.performClick(nil)
                }
                dashboardView.snapshot = quotas
                precondition(dashboardView.showingBankedResets)
                dashboardView.bankedResetsButton.performClick(nil)
                precondition(!dashboardView.showingBankedResets)
            }
            dashboardView.showCodex = true
            dashboardView.claudeResetsButton.performClick(nil)
            dashboardView.showClaude = false
            precondition(!dashboardView.showingBankedResets && dashboardView.claudeResetsButton.isHidden)
            dashboardView.showClaude = true
            dashboardView.bankedResetsButton.performClick(nil)
            dashboardView.showCodex = false
            precondition(!dashboardView.showingBankedResets && dashboardView.bankedResetsButton.isHidden)
            dashboardView.showCodex = true
            let iconScreen = NSImage(size: NSSize(width: 64, height: 18), flipped: true) { rect in
                NSColor.cyan.setFill()
                rect.fill()
                return true
            }
            let awakeIcon = displaySleepIcon(screen: iconScreen, brightness: 1).tiffRepresentation
            let asleepIcon = displaySleepIcon(screen: iconScreen, brightness: 0).tiffRepresentation
            dashboardView.setRefreshing(true)
            let refreshAnimationStarted = dashboardView.refreshButton.isHidden
            let refreshPoint = dashboardView.convert(NSPoint(x: 605, y: 192), to: dashboardHost)
            precondition(dashboardHost.hitTest(refreshPoint) !== dashboardView.refreshButton)
            dashboardView.setRefreshing(false)
            precondition(dashboardHost.hitTest(refreshPoint) === dashboardView.refreshButton)
            for active in [true, false, true, false] {
                dashboardView.setRefreshing(active)
                precondition((dashboardHost.hitTest(refreshPoint) === dashboardView.refreshButton) == !active)
            }
            let bundledIcon = Bundle.main.bundleURL.pathExtension != "app"
                || Bundle.main.url(forResource: "CodexIcon", withExtension: "png").flatMap(NSImage.init(contentsOf:)) != nil
            let bundledAppIcon = Bundle.main.bundleURL.pathExtension != "app"
                || Bundle.main.url(forResource: "QuotaDisplay", withExtension: "icns").flatMap(NSImage.init(contentsOf:)) != nil
            let sparkleConfigured = Bundle.main.bundleURL.pathExtension != "app"
                || ((Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String)?.hasPrefix("https://") == true
                    && (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?.isEmpty == false)
            guard
                claudeGood, !claudeWrongMode, codexGood, !codexWrongMode,
                quotas?.codex.weekly.remainingPercent == 93,
                quotas?.codex.plan == "Pro 200",
                quotas?.claude.fiveHour.remainingPercent == 100,
                quotas?.claude.plan == "Ultra",
                quotas?.claude.fableWeekly.remainingPercent == 72,
                quotas?.displayCodex == true, quotas?.displayClaude == false,
                sleepingQuotas?.sleep == sleep, sleepResponsesValid,
                sleepRoundTrip == sleep, sleepFields.schedule == sleep,
                awakeIcon != nil, asleepIcon != nil, awakeIcon != asleepIcon,
                !DisplaySleep(startMinute: 420, endMinute: 420).valid,
                !DisplaySleep(startMinute: -1).valid,
                !DisplaySleep(endMinute: 1440).valid,
                !DisplaySleep(timezone: "Missing/Zone").valid,
                (desktopQuotas?["five_hour"] as? [String: Any])?["used_percent"] as? Int == 12,
                (desktopQuotas?["weekly"] as? [String: Any])?["used_percent"] as? Int == 39,
                (desktopQuotas?["fable_weekly"] as? [String: Any])?["used_percent"] as? Int == 81,
                (desktopLimitsQuotas?["fable_weekly"] as? [String: Any])?["used_percent"] as? Int == 65,
                desktopQuotas?["plan"] as? String == "Max",
                desktopLimitsQuotas?["plan"] == nil,
                upgradedQuotas?["plan"] as? String == "Ultra",
                bridgeUpdated, installedBridgePathsFound,
                installedBridgeURL(in: nil) == nil,
                installedBridgeURL(in: Data("invalid plist".utf8)) == nil,
                credential?.accessToken == "test-token",
                editMenu?.items.first(where: { $0.keyEquivalent == "v" })?.action == #selector(NSText.paste(_:)),
                compactRemainingText(quotas!.codex.weekly, percent: true) == "93%",
                hourlyReset == "2h 30m",
                weeklyReset == "5j 2h",
                expectedHalf == 50,
                localBridge?.absoluteString == "http://127.0.0.1:8788",
                remoteBridge?.host == "192.168.1.20", remoteBridge?.port == 8788,
                bridgeBaseURL(from: "ftp://192.168.1.20:8788") == nil,
                bridgeBaseURL(from: "http://192.168.1.20:8788/extra") == nil,
                singleProvider.codex?.width == 608, singleProvider.claude == nil,
                bothProviders.codex?.width == 300, bothProviders.claude?.minX == 316,
                statusSnapshots.count == 24, Set(statusSnapshots.prefix(12)).count >= 10,
                bundledStatusIcons,
                dashboardView.refreshButton.image != nil,
                providerGlyphsPresent, footerGlyphsPresent, providerIconsAnimate,
                refreshAnimationStarted,
                !dashboardView.refreshButton.isHidden,
                dateText(Int(Date().timeIntervalSince1970), timeOnly: true).count == 5,
                shellQuoted("a'b") == "'a'\\''b'",
                bundledIcon, bundledAppIcon,
                sparkleConfigured,
                quotas?.apiAddress == "192.168.1.252:8788",
                autoLaunchOn == true, autoLaunchOff == false,
                parsedLaunchPID == 4321
            else { exit(1) }
            dashboardView.quotaPageButton.performClick(nil)
            precondition(dashboardView.quotaPage == 1 && dashboardView.bankedResetsButton.isHidden && dashboardView.claudeResetsButton.isHidden)
            dashboardView.quotaPageButton.performClick(nil)
            precondition(dashboardView.quotaPage == 0)
            if CommandLine.arguments.contains("--more-quotas") {
                var extraQuotas = quotas!
                extraQuotas.gemini = providerQuotas(geminiSample)
                extraQuotas.grok = providerQuotas(grokSample)
                dashboardView.snapshot = extraQuotas
                dashboardView.quotaPageButton.performClick(nil)
            }
            if CommandLine.arguments.contains("--banked-resets") {
                dashboardView.bankedResetsButton.performClick(nil)
            }
            if CommandLine.arguments.contains("--claude-resets") {
                dashboardView.claudeResetsButton.performClick(nil)
            }
            if let index = CommandLine.arguments.firstIndex(of: "--snapshot"),
               CommandLine.arguments.indices.contains(index + 1),
               let bitmap = dashboardView.bitmapImageRepForCachingDisplay(in: dashboardView.bounds) {
                dashboardView.cacheDisplay(in: dashboardView.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
                do { try png.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])) }
                catch { fputs("Dashboard snapshot failed: \(error)\n", stderr); exit(1) }
            }
            print("quota menu self-test: ok")
            return
        }
        let app = NSApplication.shared
        let delegate = MenuController()
        app.delegate = delegate
        app.run()
    }
}
