import Foundation

/// Single source of truth for how NOVA identifies itself to websites.
///
/// NOVA runs on Apple's WebKit, so it identifies itself as what it really is: a WebKit browser
/// whose `Version/` token matches the installed iPadOS release. The previous build advertised
/// `CriOS/131` + `Version/17.4` on an iPadOS 15 engine. That made sites (Google included) serve
/// JavaScript bundles written for engines that are years newer than WebKit 15, which is a
/// plausible cause of pages that stay blank, and it is also exactly the kind of impersonation
/// identity providers treat as hostile.
enum BrowserIdentity {
    /// "15.8" on iPadOS 15.8.x. Falls back to a sane value if the OS reports something odd.
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        guard v.majorVersion >= 13 else { return "15.0" }
        return "\(v.majorVersion).\(v.minorVersion)"
    }

    private static var underscoredOSVersion: String {
        osVersion.replacingOccurrences(of: ".", with: "_")
    }

    /// Suffix WebKit appends to its own generated User-Agent (WKWebViewConfiguration.applicationNameForUserAgent).
    /// No "Mobile/" token on purpose: it keeps tablet-class layouts on iPad, which is what NOVA wants.
    static var applicationNameForUserAgent: String {
        "Version/\(osVersion) Safari/605.1.15"
    }

    /// Used only when the user explicitly requests the desktop site for a tab.
    static var desktopUserAgent: String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(osVersion) Safari/605.1.15"
    }

    /// UA for NOVA's own URLSession downloads (matches what the WebView would send).
    static var downloadUserAgent: String {
        "Mozilla/5.0 (iPad; CPU OS \(underscoredOSVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(osVersion) Safari/605.1.15"
    }

    // MARK: - Authentication hosts

    /// Identity-provider hosts. Content blocking and aggressive page scripting must never interfere here.
    private static let authenticationHostSuffixes: [String] = [
        "accounts.google.com",
        "accounts.youtube.com",
        "appleid.apple.com",
        "idmsa.apple.com",
        "login.microsoftonline.com",
        "login.live.com",
        "login.microsoft.com",
        "github.com",
        "gitlab.com",
        "facebook.com",
        "auth0.com",
        "okta.com"
    ]

    /// Hosts whose popups are almost always OAuth / Identity flows that rely on `window.opener`.
    static func isAuthenticationHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return authenticationHostSuffixes.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// Google rejects sign-in from some embedded user agents with a dedicated error page.
    /// When we detect it we hand the sign-in to the system browser instead of leaving a dead page.
    static func looksLikeEmbeddedSignInRejection(_ url: URL?) -> Bool {
        guard let url = url, let host = url.host?.lowercased() else { return false }
        guard host == "accounts.google.com" || host.hasSuffix(".google.com") else { return false }
        let full = url.absoluteString.lowercased()
        return full.contains("disallowed_useragent")
            || full.contains("/signin/rejected")
            || full.contains("/signin/oauth/error")
    }

    // MARK: - Registrable domain helper

    private static let twoLevelPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au",
        "co.nz", "co.jp", "ne.jp", "or.jp", "com.br", "com.mx", "com.ar",
        "com.co", "com.pe", "com.cl", "com.tr", "com.cn", "com.hk", "com.sg",
        "co.in", "co.kr", "co.za", "com.ua", "com.pl", "com.es"
    ]

    /// "ads.example.co.uk" -> "example.co.uk"; "sub.example.com" -> "example.com".
    static func registrableDomain(of host: String) -> String {
        let parts = host.lowercased().split(separator: ".").map(String.init)
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if twoLevelPublicSuffixes.contains(lastTwo), parts.count >= 3 {
            return parts.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }
}
