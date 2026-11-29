import Foundation
import UIKit

enum BrowserIdentity {
    /// Returns the real iPadOS major.minor version (e.g. "15.8") without falsifying OS or browser engine.
    static var osVersion: String {
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        return "\(ver.majorVersion).\(ver.minorVersion)"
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

    static func isAuthenticationHost(_ host: String) -> Bool {
        let clean = URLResolver.normalizeDomainString(host)
        guard !clean.isEmpty else { return false }
        let providers = [
            "accounts.google.com",
            "accounts.youtube.com",
            "myaccount.google.com",
            "drive.google.com",
            "docs.google.com",
            "apis.google.com",
            "gstatic.com",
            "googleusercontent.com",
            "recaptcha.net",
            "appleid.apple.com",
            "idmsa.apple.com",
            "login.microsoftonline.com",
            "login.live.com",
            "login.microsoft.com",
            "github.com",
            "gitlab.com",
            "facebook.com",
            "auth0.com",
            "okta.com",
            "paypal.com"
        ]
        return providers.contains { clean == $0 || clean.hasSuffix(".\($0)") }
    }

    static func looksLikeEmbeddedSignInRejection(_ url: URL?) -> Bool {
        guard let url = url else { return false }
        let host = (url.host ?? "").lowercased()
        let abs = url.absoluteString.lowercased()
        guard host.contains("google.") || host.contains("youtube.") else { return false }
        return abs.contains("disallowed_useragent")
            || abs.contains("/signin/rejected")
            || abs.contains("/signin/oauth/error")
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
}
