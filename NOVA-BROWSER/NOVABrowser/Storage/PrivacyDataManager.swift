import Foundation
import WebKit

struct StorageBreakdown: Equatable {
    var downloadsBytes: Int64 = 0
    var tabStatesBytes: Int64 = 0
    var tabThumbsBytes: Int64 = 0
    var urlCacheBytes: Int64 = 0

    var totalAppManagedBytes: Int64 {
        downloadsBytes + tabStatesBytes + tabThumbsBytes + urlCacheBytes
    }
}

struct WebsiteDataRecordItem: Identifiable {
    let id = UUID()
    let displayName: String
    let dataTypes: Set<String>
    let record: WKWebsiteDataRecord
}

enum PrivacyDataManager {
    private static let legacyPersistedCookiesKey = "nova_persisted_cookies_v1"

    /// Removes the legacy plaintext UserDefaults cookie backup if present.
    /// WKWebsiteDataStore.default() persists WebKit cookies natively in its protected container.
    @MainActor
    static func purgeLegacyCookieBackup() {
        if UserDefaults.standard.object(forKey: legacyPersistedCookiesKey) != nil {
            UserDefaults.standard.removeObject(forKey: legacyPersistedCookiesKey)
        }
    }

    /// Reads in-memory cookies from WKWebsiteDataStore for a direct URLSession download without persisting them.
    @MainActor
    static func cookieHeaderFields(for url: URL, incognito: Bool) async -> [String: String] {
        guard !incognito else { return [:] }
        let cookieStore = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            cookieStore.getAllCookies { allCookies in
                continuation.resume(returning: allCookies)
            }
        }
        let now = Date()
        let host = (url.host ?? "").lowercased()
        let path = url.path.isEmpty ? "/" : url.path
        let isHTTPS = url.scheme?.lowercased() == "https"

        let matching = cookies.filter { cookie in
            if let exp = cookie.expiresDate, exp < now {
                return false
            }
            if cookie.isSecure && !isHTTPS {
                return false
            }
            let cookieDomain = cookie.domain.lowercased()
            let domainMatch: Bool
            if cookieDomain.hasPrefix(".") {
                let bare = String(cookieDomain.dropFirst())
                domainMatch = host == bare || host.hasSuffix(cookieDomain)
            } else {
                domainMatch = host == cookieDomain
            }
            guard domainMatch else { return false }
            let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
            return path.hasPrefix(cookiePath)
        }

        guard !matching.isEmpty else { return [:] }
        return HTTPCookie.requestHeaderFields(with: matching)
    }

    static func calculateStorageBreakdown(downloadsDirectory: URL) -> StorageBreakdown {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let statesDir = caches.appendingPathComponent("NOVABrowser/TabStates", isDirectory: true)
        let thumbsDir = caches.appendingPathComponent("NOVABrowser/TabThumbs", isDirectory: true)

        return StorageBreakdown(
            downloadsBytes: directorySize(at: downloadsDirectory, excludingHiddenPrefix: true),
            tabStatesBytes: directorySize(at: statesDir, excludingHiddenPrefix: false),
            tabThumbsBytes: directorySize(at: thumbsDir, excludingHiddenPrefix: false),
            urlCacheBytes: Int64(URLCache.shared.currentDiskUsage)
        )
    }

    @MainActor
    static func fetchWebsiteDataRecords() async -> [WebsiteDataRecordItem] {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records: [WKWebsiteDataRecord] = await withCheckedContinuation { continuation in
            store.fetchDataRecords(ofTypes: types) { fetched in
                continuation.resume(returning: fetched)
            }
        }
        return records
            .map { WebsiteDataRecordItem(displayName: $0.displayName, dataTypes: $0.dataTypes, record: $0) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    @MainActor
    static func removeWebsiteDataRecords(_ records: [WKWebsiteDataRecord], completion: @escaping () -> Void) {
        guard !records.isEmpty else {
            completion()
            return
        }
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, for: records) {
            Task { @MainActor in
                completion()
            }
        }
    }

    @MainActor
    static func clearSiteData(forHost host: String, completion: @escaping () -> Void) {
        let normalized = URLResolver.normalizeDomainString(host)
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let matching = records.filter { record in
                let name = URLResolver.normalizeDomainString(record.displayName)
                return name == normalized || name.hasSuffix(".\(normalized)") || normalized.hasSuffix(".\(name)")
            }
            guard !matching.isEmpty else {
                Task { @MainActor in completion() }
                return
            }
            store.removeData(ofTypes: types, for: matching) {
                Task { @MainActor in
                    completion()
                }
            }
        }
    }

    @MainActor
    static func clearCacheOnly(completion: @escaping () -> Void) {
        let store = WKWebsiteDataStore.default()
        let cacheTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache
        ]
        store.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) {
            URLCache.shared.removeAllCachedResponses()
            Task { @MainActor in
                completion()
            }
        }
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

    private static func directorySize(at url: URL, excludingHiddenPrefix: Bool) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if excludingHiddenPrefix && fileURL.lastPathComponent.hasPrefix(".") {
                continue
            }
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
