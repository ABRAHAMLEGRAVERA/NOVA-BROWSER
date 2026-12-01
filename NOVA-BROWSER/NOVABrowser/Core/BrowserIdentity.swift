import Foundation
import UIKit
import WebKit

enum HTTPSUpgradeDisposition: Equatable {
    case rejectDoNotDowngrade
    case offerUnencryptedFallback
}

enum HTTPSUpgradePolicy {
    /// Classifies an error encountered while upgrading an `http://` URL to `https://`.
    /// TLS/certificate failures NEVER fall back to HTTP. Only connection refused or timed out may prompt.
    static func disposition(for error: NSError) -> HTTPSUpgradeDisposition {
        guard error.domain == NSURLErrorDomain else {
            return .rejectDoNotDowngrade
        }
        let code = error.code
        // TLS & certificate errors (-1200 ... -1206) must never downgrade to HTTP.
        if (-1206 ... -1200).contains(code) {
            return .rejectDoNotDowngrade
        }
        switch code {
        case NSURLErrorCannotConnectToHost, NSURLErrorTimedOut:
            return .offerUnencryptedFallback
        default:
            return .rejectDoNotDowngrade
        }
    }
}

enum BrowserIdentity {
    private static let uaLock = NSLock()
    private static var measuredSystemUserAgent: String?
    private static var uaProbeWebView: WKWebView?

    /// Returns the real iPadOS major.minor version (e.g. "15.8") without falsifying OS or browser engine.
    static var osVersion: String {
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        return "\(ver.majorVersion).\(ver.minorVersion)"
    }

    /// Reads the real WebKit navigator.userAgent once at startup so diagnostics and fallback strings match Safari on iPadOS 15.8.
    @MainActor
    static func probeSystemUserAgentIfNeeded() {
        uaLock.lock()
        let alreadyMeasured = measuredSystemUserAgent != nil || uaProbeWebView != nil
        uaLock.unlock()
        guard !alreadyMeasured else { return }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.applicationNameForUserAgent = applicationNameForUserAgent
        let probe = WKWebView(frame: .zero, configuration: config)
        uaLock.lock()
        uaProbeWebView = probe
        uaLock.unlock()

        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak probe] in
            uaLock.lock()
            let stillActive = (probe != nil && uaProbeWebView === probe)
            if stillActive {
                uaProbeWebView = nil
            }
            uaLock.unlock()
            if stillActive {
                probe?.stopLoading()
            }
        }

        probe.evaluateJavaScript("navigator.userAgent") { result, _ in
            let ua = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            uaLock.lock()
            if let ua = ua, !ua.isEmpty {
                var normalized = ua
                if !normalized.contains("Version/") {
                    normalized += " Version/\(osVersion)"
                }
                if !normalized.contains("Safari/") {
                    normalized += " Safari/605.1.15"
                }
                measuredSystemUserAgent = normalized
            }
            if uaProbeWebView === probe {
                uaProbeWebView = nil
            }
            uaLock.unlock()
            probe.stopLoading()
        }
    }

    static var effectiveUserAgent: String {
        uaLock.lock()
        let cached = measuredSystemUserAgent
        uaLock.unlock()
        if let cached = cached {
            return cached
        }
        return downloadUserAgent
    }

    /// Honest WebKit/Safari application name appended by WKWebView.
    /// Deliberately omits the "Mobile/" token so tablet-sized sites (like YouTube) preserve tablet/desktop controls.
    static var applicationNameForUserAgent: String {
        "Version/\(osVersion) Safari/605.1.15"
    }

    /// Desktop macOS Safari User-Agent using matching Safari/WebKit family without spoofing Chrome/Chromium.
    static var desktopUserAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(osVersion) Safari/605.1.15"
    }

    /// Honest iPadOS User-Agent for URLSession downloads and translation requests.
    static var downloadUserAgent: String {
        let parts = osVersion.split(separator: ".")
        let osToken = parts.joined(separator: "_")
        return "Mozilla/5.0 (iPad; CPU OS \(osToken) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(osVersion) Safari/605.1.15"
    }

    /// Strict OAuth / sign-in hosts exempted in the fast navigation/popup filter and password autofill.
    static let loginHosts: [String] = [
        "accounts.google.com",
        "accounts.youtube.com",
        "myaccount.google.com",
        "appleid.apple.com",
        "idmsa.apple.com",
        "login.microsoftonline.com",
        "login.live.com",
        "login.microsoft.com",
        "auth.openai.com",
        "auth0.openai.com",
        "auth0.com"
    ]

    /// Essential web service hosts protected ONLY in WebKit WKContentRuleList safeguards and prototype isolation.
    static let essentialServiceHosts: [String] = [
        "drive.google.com",
        "docs.google.com",
        "apis.google.com",
        "gstatic.com",
        "googleusercontent.com",
        "recaptcha.net",
        "hcaptcha.com",
        "chatgpt.com",
        "chat.openai.com",
        "api.openai.com",
        "oaistatic.com",
        "oaiusercontent.com",
        "challenges.cloudflare.com",
        "turnstile.cloudflare.com"
    ]

    static func isLoginHost(_ host: String) -> Bool {
        let clean = URLResolver.normalizeDomainString(host)
        guard !clean.isEmpty else { return false }
        return loginHosts.contains { clean == $0 || clean.hasSuffix(".\($0)") }
    }

    /// Compatibility wrapper preserving strict login-only semantics.
    static func isAuthenticationHost(_ host: String) -> Bool {
        isLoginHost(host)
    }

    /// Hosts for OAuth, Turnstile/CAPTCHAs, ChatGPT/OpenAI, and Google Docs/Drive where tracker/prototype overrides stay passive.
    static func isSensitiveAuthOrAIHost(_ host: String) -> Bool {
        let clean = URLResolver.normalizeDomainString(host)
        guard !clean.isEmpty else { return false }
        if isLoginHost(clean) {
            return true
        }
        return essentialServiceHosts.contains { clean == $0 || clean.hasSuffix(".\($0)") }
    }

    static func looksLikeEmbeddedSignInRejection(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        let host = (url.host ?? "").lowercased()
        let abs = url.absoluteString.lowercased()
        if host.contains("google.") || host.contains("youtube.") {
            return abs.contains("disallowed_useragent")
                || abs.contains("/signin/rejected")
                || abs.contains("/signin/oauth/error")
        }
        if host.contains("openai.com") || host.contains("chatgpt.com") || host.contains("auth0.com") {
            return abs.contains("disallowed_useragent")
                || abs.contains("unsupported_browser")
                || abs.contains("unsupported_webview")
                || abs.contains("error=access_denied")
        }
        return false
    }

    static func signInRejectionReasonToken(in url: URL?) -> String? {
        guard let abs = url?.absoluteString.lowercased() else { return nil }
        if abs.contains("disallowed_useragent") { return "disallowed_useragent" }
        if abs.contains("/signin/rejected") { return "signin/rejected" }
        if abs.contains("/signin/oauth/error") { return "signin/oauth/error" }
        if abs.contains("unsupported_browser") { return "unsupported_browser" }
        if abs.contains("unsupported_webview") { return "unsupported_webview" }
        if abs.contains("error=access_denied") { return "access_denied" }
        return nil
    }

    private static let twoLevelPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk",
        "com.br", "org.br", "net.br",
        "com.mx", "org.mx", "gob.mx",
        "com.ar", "com.co", "com.pe", "com.cl", "com.ve", "com.ec", "com.uy",
        "com.au", "net.au", "org.au",
        "co.jp", "ne.jp", "or.jp",
        "co.kr", "com.cn", "com.tw", "com.hk",
        "co.nz", "co.za", "co.in", "com.es", "org.es", "com.tr"
    ]

    /// Extracts the registrable domain (e.g. "bbc.co.uk" from "news.bbc.co.uk", "example.com" from "ads.example.com").
    static func registrableDomain(of host: String) -> String {
        let clean = URLResolver.normalizeDomainString(host)
        let labels = clean.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return clean }
        let lastTwo = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
        if labels.count >= 3 && twoLevelPublicSuffixes.contains(lastTwo) {
            return "\(labels[labels.count - 3]).\(lastTwo)"
        }
        return lastTwo
    }

    /// Allows unrequested script popups ONLY when destination is nil/about:blank, a strict login host, or the same registrable domain as the opener page.
    static func shouldAllowScriptPopup(targetURL: URL?, sourceHost: String?) -> Bool {
        guard let url = targetURL else {
            return true
        }
        let abs = url.absoluteString.lowercased()
        if abs == "about:blank" || abs.hasPrefix("about:blank#") {
            return true
        }
        guard let targetHost = url.host?.lowercased(), !targetHost.isEmpty else {
            return false
        }
        if isLoginHost(targetHost) {
            return true
        }
        if let sourceHost = sourceHost, !sourceHost.isEmpty {
            return registrableDomain(of: targetHost) == registrableDomain(of: sourceHost)
        }
        return false
    }

    static func looksLikeUnsupportedModernJS(_ message: String) -> Bool {
        let lower = message.lowercased()
        let cues = [
            "invalid regular expression",
            "lookbehind",
            "syntaxerror",
            "unexpected token",
            "object.hasown",
            "array.prototype.at",
            "structuredclone",
            "navigator.locks",
            "abortsignal.timeout",
            "promise.withresolvers",
            "globalthis",
            "replaceall",
            "can't find variable",
            "cant find variable",
            "is not a function"
        ]
        return cues.contains { lower.contains($0) }
    }
}
