import Foundation
import WebKit

enum PrivacyDataManager {
    /// Key used by earlier NOVA builds, which mirrored every cookie (including session and sign-in cookies)
    /// as plaintext into UserDefaults. That copy was a credential-exposure risk, and restoring stale copies
    /// at launch could also overwrite fresher session cookies and break Google sign-in. WebKit already
    /// persists cookies itself in `WKWebsiteDataStore.default()`, so the mirror was removed.
    private static let legacyPersistedCookiesKey = "nova_persisted_cookies_v1"

    /// Deletes the legacy plaintext cookie mirror (safe to call on every launch).
    static func purgeLegacyCookieBackup() {
        UserDefaults.standard.removeObject(forKey: legacyPersistedCookiesKey)
    }

    /// `Cookie` header for a request NOVA makes itself (e.g. URLSession downloads that need the user's
    /// signed-in session). Cookies are read on demand from WebKit's store and are never copied to disk.
    @MainActor
    static func cookieHeaderFields(for url: URL, incognito: Bool = false) async -> [String: String] {
        guard !incognito else { return [:] }
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        let host = url.host?.lowercased() ?? ""
        let isSecure = url.scheme?.lowercased() == "https"
        let path = url.path.isEmpty ? "/" : url.path
        let now = Date()
        let matching = cookies.filter { cookie in
            if let expires = cookie.expiresDate, expires < now { return false }
            if cookie.isSecure && !isSecure { return false }
            let domain = cookie.domain.lowercased()
            let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let domainMatches = host == bare || host.hasSuffix(".\(bare)")
            guard domainMatches else { return false }
            return path.hasPrefix(cookie.path)
        }
        guard !matching.isEmpty else { return [:] }
        return HTTPCookie.requestHeaderFields(with: matching)
    }

    @MainActor
    static func clearCookies(completion: @escaping () -> Void) {
        purgeLegacyCookieBackup()
        let store = WKWebsiteDataStore.default()
        let types: Set<String> = [WKWebsiteDataTypeCookies]
        store.removeData(ofTypes: types, modifiedSince: .distantPast) {
            HTTPCookieStorage.shared.removeCookies(since: .distantPast)
            Task { @MainActor in
                completion()
            }
        }
    }

    @MainActor
    static func clearAllBrowsingData(completion: @escaping () -> Void) {
        purgeLegacyCookieBackup()
        let store = WKWebsiteDataStore.default()
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: allTypes, modifiedSince: .distantPast) {
            HTTPCookieStorage.shared.removeCookies(since: .distantPast)
            URLCache.shared.removeAllCachedResponses()
            Task { @MainActor in
                completion()
            }
        }
    }
}
