import Foundation
import UIKit
import WebKit

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

final class WebTabRuntime {
    let tabID: UUID
    let isIncognito: Bool
    let webView: WKWebView
    let coordinator: WebViewCoordinator
    var lastUsedAt: Date
    var hasLoadedInitialURL: Bool = false
    var didRestoreInteractionState: Bool = false

    init(
        tabID: UUID,
        isIncognito: Bool,
        webView: WKWebView,
        coordinator: WebViewCoordinator,
        lastUsedAt: Date = Date()
    ) {
        self.tabID = tabID
        self.isIncognito = isIncognito
        self.webView = webView
        self.coordinator = coordinator
        self.lastUsedAt = lastUsedAt
    }

    func tearDown() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.configuration.userContentController.removeAllContentRuleLists()
        coordinator.invalidateObservers()
    }
}

@MainActor
final class WebViewPool {
    static let maxLiveWebViewsForiPadAir2 = 4
    private static let maxInMemoryInteractionStates = 12
    private static let standaloneDarkScriptMarker = "/* __NOVA_STANDALONE_DARK_SCRIPT__ */"

    private var runtimes: [UUID: WebTabRuntime] = [:]
    private var inMemoryInteractionStates: [UUID: Any] = [:]
    private var inMemoryStateOrder: [UUID] = []
    private var lastActiveTabID: UUID?
    private let sharedNormalProcessPool = WKProcessPool()
    private var incognitoDataStore: WKWebsiteDataStore = .nonPersistent()
    private var memoryWarningObserver: NSObjectProtocol?

    private let statesDirectory: URL
    private let diskQueue = DispatchQueue(label: "com.novabrowser.tabStates", qos: .utility)

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.statesDirectory = caches.appendingPathComponent("NOVABrowser/TabStates", isDirectory: true)
        try? FileManager.default.createDirectory(at: statesDirectory, withIntermediateDirectories: true)

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                NovaDiagnosticsLogger.shared.recordBreadcrumb(
                    action: "memoria",
                    rawURL: nil,
                    isIncognito: false,
                    liveWebViewCount: self.runtimes.count,
                    details: "didReceiveMemoryWarningNotification -> evict background tabs"
                )
                // Never destroy the active tab on low memory; save and evict only background tabs
                self.evictBackgroundWebViews(keepingActiveID: self.lastActiveTabID)
            }
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var liveWebViewsCount: Int {
        runtimes.count
    }

    func runtime(for tabID: UUID) -> WebTabRuntime? {
        runtimes[tabID]
    }

    func anyLiveWebView() -> WKWebView? {
        if let activeID = lastActiveTabID, let activeRuntime = runtimes[activeID] {
            return activeRuntime.webView
        }
        return runtimes.values.sorted(by: { $0.lastUsedAt > $1.lastUsedAt }).first?.webView
    }

    func markActiveTab(_ tabID: UUID) {
        lastActiveTabID = tabID
        runtimes[tabID]?.lastUsedAt = Date()
    }

    func getOrCreateRuntime(
        for tab: BrowserTab,
        adBlockerRuleList: WKContentRuleList?,
        settings: BrowserSettings,
        isWhitelisted: Bool,
        coordinatorFactory: (UUID) -> WebViewCoordinator
    ) -> WebTabRuntime {
        lastActiveTabID = tab.id

        if let existing = runtimes[tab.id] {
            existing.lastUsedAt = Date()
            existing.coordinator.setDesktopMode(tab.isDesktopMode)
            return existing
        }

        evictIfNeeded(excluding: tab.id)

        let config = WKWebViewConfiguration()
        if tab.isIncognito {
            config.websiteDataStore = incognitoDataStore
            config.processPool = WKProcessPool()
        } else {
            config.websiteDataStore = .default()
            config.processPool = sharedNormalProcessPool
        }

        config.applicationNameForUserAgent = BrowserIdentity.applicationNameForUserAgent
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // Allow async JS-initiated OAuth popups (ChatGPT, YouTube, etc.); createWebViewWith restricts script popups.
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        if #available(iOS 15.4, *) {
            config.preferences.isElementFullscreenEnabled = true
        }

        let webpagePrefs = WKWebpagePreferences()
        webpagePrefs.allowsContentJavaScript = true
        webpagePrefs.preferredContentMode = tab.isDesktopMode ? .desktop : .recommended
        config.defaultWebpagePreferences = webpagePrefs

        let coordinator = coordinatorFactory(tab.id)
        coordinator.setDesktopMode(tab.isDesktopMode)
        let weakHandler = WeakScriptMessageHandler(delegate: coordinator)
        let userContent = WKUserContentController()
        userContent.add(weakHandler, name: "novaTracker")
        userContent.add(weakHandler, name: "novaVideo")
        userContent.add(weakHandler, name: "novaPageEvent")
        userContent.add(weakHandler, name: "novaBlobDownload")
        userContent.add(weakHandler, name: "novaJSError")
        userContent.addUserScript(Self.makeJSErrorMonitorScript())
        userContent.addUserScript(Self.makeCompatPolyfillScript())
        if settings.adBlockerEnabled && settings.enableYouTubeScripts {
            userContent.addUserScript(Self.makeYouTubeAdPruneScript())
        }
        userContent.addUserScript(Self.makeVideoAndFullscreenEarlyScript(
            enableBlobDownloadCapture: settings.enableBlobDownloadCapture
        ))
        userContent.addUserScript(Self.makeShieldAndVideoEndScript(settings: settings))

        if settings.adBlockerEnabled, !isWhitelisted, let ruleList = adBlockerRuleList {
            userContent.add(ruleList)
        }
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        if tab.isDesktopMode {
            webView.customUserAgent = BrowserIdentity.desktopUserAgent
        }
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = true
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        coordinator.attachObservers(to: webView)

        let runtime = WebTabRuntime(
            tabID: tab.id,
            isIncognito: tab.isIncognito,
            webView: webView,
            coordinator: coordinator
        )

        if !tab.isStartPage, let savedState = loadSavedInteractionState(for: tab.id, isIncognito: tab.isIncognito) {
            webView.interactionState = savedState
            if webView.url != nil || webView.backForwardList.currentItem != nil {
                runtime.hasLoadedInitialURL = true
                runtime.didRestoreInteractionState = true
            } else {
                discardSavedInteractionState(for: tab.id)
            }
        }

        runtimes[tab.id] = runtime
        return runtime
    }

    func applyForceDarkMode(_ enabled: Bool) {
        let js = Self.forceDarkModeToggleJS(enabled: enabled)
        for (_, runtime) in runtimes {
            let controller = runtime.webView.configuration.userContentController
            let currentScripts = controller.userScripts
            let kept = currentScripts.filter { !$0.source.contains(Self.standaloneDarkScriptMarker) }
            controller.removeAllUserScripts()
            for script in kept {
                controller.addUserScript(script)
            }
            controller.addUserScript(
                WKUserScript(
                    source: "\(Self.standaloneDarkScriptMarker)\n\(js)",
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: false
                )
            )
            runtime.webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    func updateScriptFeatureFlags(_ settings: BrowserSettings) {
        let ytFlag = settings.enableYouTubeScripts ? "true" : "false"
        let dynFlag = settings.enableDynamicTranslator ? "true" : "false"
        let blobFlag = settings.enableBlobDownloadCapture ? "true" : "false"
        let pwdFlag = settings.enablePasswordAutofill ? "true" : "false"
        let adFlag = settings.adBlockerEnabled ? "true" : "false"

        let runtimeUpdateJS = """
        (function() {
            window.__novaFlags = {
                youtubeScripts: \(ytFlag),
                dynamicTranslator: \(dynFlag),
                blobCapture: \(blobFlag),
                passwordAutofill: \(pwdFlag),
                adBlocker: \(adFlag)
            };
            if (!\(ytFlag) && window.__novaYTInterval) {
                clearInterval(window.__novaYTInterval);
                window.__novaYTInterval = null;
            }
            if (!\(dynFlag) && typeof window.__novaEnableDynamicTranslation === 'function') {
                window.__novaEnableDynamicTranslation(false);
            }
        })();
        """

        for (_, runtime) in runtimes {
            let controller = runtime.webView.configuration.userContentController
            controller.removeAllUserScripts()
            controller.addUserScript(Self.makeJSErrorMonitorScript())
            controller.addUserScript(Self.makeCompatPolyfillScript())
            if settings.adBlockerEnabled && settings.enableYouTubeScripts {
                controller.addUserScript(Self.makeYouTubeAdPruneScript())
            }
            controller.addUserScript(Self.makeVideoAndFullscreenEarlyScript(
                enableBlobDownloadCapture: settings.enableBlobDownloadCapture
            ))
            controller.addUserScript(Self.makeShieldAndVideoEndScript(settings: settings))
            runtime.webView.evaluateJavaScript(runtimeUpdateJS, completionHandler: nil)
        }
    }

    func updateContentRuleList(
        _ ruleList: WKContentRuleList?,
        enabled: Bool,
        tabs: [BrowserTab],
        isWhitelistedHost: (String?) -> Bool
    ) {
        for (tabID, runtime) in runtimes {
            let controller = runtime.webView.configuration.userContentController
            controller.removeAllContentRuleLists()
            guard enabled, let ruleList = ruleList else { continue }
            let tab = tabs.first(where: { $0.id == tabID })
            if !isWhitelistedHost(tab?.currentHost) {
                controller.add(ruleList)
            }
        }
    }

    func removeRuntime(for tabID: UUID, remainingIncognitoCount: Int) {
        if let runtime = runtimes.removeValue(forKey: tabID) {
            runtime.tearDown()
        }
        discardSavedInteractionState(for: tabID)
        TabSnapshotStore.shared.remove(for: tabID)
        if lastActiveTabID == tabID {
            lastActiveTabID = nil
        }
        if remainingIncognitoCount == 0 {
            incognitoDataStore = .nonPersistent()
        }
    }

    func removeAllRuntimes() {
        for (_, runtime) in runtimes {
            runtime.tearDown()
        }
        runtimes.removeAll()
        lastActiveTabID = nil
        discardAllSavedStates()
        TabSnapshotStore.shared.removeAll()
        incognitoDataStore = .nonPersistent()
    }

    // MARK: - Snapshots & InteractionState Persistence

    func captureThumbnail(for tabID: UUID, isIncognito: Bool, completion: (() -> Void)? = nil) {
        guard let runtime = runtimes[tabID] else {
            completion?()
            return
        }
        TabSnapshotStore.shared.capture(
            webView: runtime.webView,
            tabID: tabID,
            isIncognito: isIncognito,
            completion: completion
        )
    }

    func storeInteractionState(for tabID: UUID, isIncognito: Bool) {
        guard let runtime = runtimes[tabID],
              let state = runtime.webView.interactionState else {
            return
        }
        cacheInMemoryInteractionState(state, for: tabID)
        guard !isIncognito else { return }
        writeInteractionStateToDisk(state, tabID: tabID)
    }

    func persistInteractionStatesOfLiveTabs(_ tabs: [BrowserTab]) {
        for tab in tabs where !tab.isStartPage {
            storeInteractionState(for: tab.id, isIncognito: tab.isIncognito)
        }
    }

    func loadSavedInteractionState(for tabID: UUID, isIncognito: Bool) -> Any? {
        if let cached = inMemoryInteractionStates[tabID] {
            return cached
        }
        guard !isIncognito else { return nil }
        let fileURL = stateFileURL(for: tabID)
        if let data = try? Data(contentsOf: fileURL) {
            cacheInMemoryInteractionState(data, for: tabID)
            return data
        }
        return nil
    }

    private func cacheInMemoryInteractionState(_ state: Any, for tabID: UUID) {
        inMemoryInteractionStates[tabID] = state
        inMemoryStateOrder.removeAll { $0 == tabID }
        inMemoryStateOrder.append(tabID)
        while inMemoryStateOrder.count > Self.maxInMemoryInteractionStates {
            let evictedID = inMemoryStateOrder.removeFirst()
            inMemoryInteractionStates.removeValue(forKey: evictedID)
        }
    }

    func discardSavedInteractionState(for tabID: UUID) {
        inMemoryInteractionStates.removeValue(forKey: tabID)
        inMemoryStateOrder.removeAll { $0 == tabID }
        let fileURL = stateFileURL(for: tabID)
        diskQueue.async {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func discardAllSavedStates() {
        inMemoryInteractionStates.removeAll()
        inMemoryStateOrder.removeAll()
        let dir = statesDirectory
        diskQueue.async {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    func pruneSavedStates(keeping validTabIDs: Set<UUID>) {
        inMemoryInteractionStates = inMemoryInteractionStates.filter { validTabIDs.contains($0.key) }
        inMemoryStateOrder.removeAll { !validTabIDs.contains($0) }
        let dir = statesDirectory
        diskQueue.async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                return
            }
            for file in files {
                let stem = file.deletingPathExtension().lastPathComponent
                if let uuid = UUID(uuidString: stem), !validTabIDs.contains(uuid) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    nonisolated func savedTabStatesDiskBytes() -> Int64 {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("NOVABrowser/TabStates", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey])
            return sum + Int64(vals?.fileSize ?? 0)
        }
    }

    func evictBackgroundWebViews(keepingActiveID activeID: UUID?) {
        let candidates = runtimes.values
            .filter { $0.tabID != activeID }
            .sorted { $0.lastUsedAt < $1.lastUsedAt }

        for candidate in candidates {
            storeInteractionState(for: candidate.tabID, isIncognito: candidate.isIncognito)
            candidate.tearDown()
            runtimes.removeValue(forKey: candidate.tabID)
        }
    }

    private func evictIfNeeded(excluding activeID: UUID) {
        let availBytes = NovaDiagnosticsLogger.availableMemoryBytes()
        let lowMemoryThreshold: UInt64 = 180 * 1024 * 1024
        let effectiveMax = (availBytes > 0 && availBytes < lowMemoryThreshold) ? 2 : Self.maxLiveWebViewsForiPadAir2

        while runtimes.count >= effectiveMax {
            let oldest = runtimes.values
                .filter { $0.tabID != activeID }
                .min { $0.lastUsedAt < $1.lastUsedAt }
            guard let victim = oldest else { break }
            NovaDiagnosticsLogger.shared.recordBreadcrumb(
                action: "memoria",
                rawURL: nil,
                isIncognito: victim.isIncognito,
                liveWebViewCount: runtimes.count,
                details: "Evict WebView limite=\(effectiveMax) ram=\(availBytes / (1024 * 1024))MB"
            )
            storeInteractionState(for: victim.tabID, isIncognito: victim.isIncognito)
            victim.tearDown()
            runtimes.removeValue(forKey: victim.tabID)
        }
    }

    func trimMemoryForBackground(keepingActiveTabID activeID: UUID?, mruTabID: UUID? = nil) {
        var keepSet = Set<UUID>()
        if let activeID = activeID {
            keepSet.insert(activeID)
        }
        if let mruTabID = mruTabID {
            keepSet.insert(mruTabID)
        }
        let candidates = runtimes.values
            .filter { !keepSet.contains($0.tabID) }
            .sorted { $0.lastUsedAt < $1.lastUsedAt }

        for candidate in candidates {
            storeInteractionState(for: candidate.tabID, isIncognito: candidate.isIncognito)
            candidate.tearDown()
            runtimes.removeValue(forKey: candidate.tabID)
        }
    }

    private func writeInteractionStateToDisk(_ state: Any, tabID: UUID) {
        let dest = stateFileURL(for: tabID)
        if let rawData = state as? Data {
            diskQueue.async {
                try? rawData.write(to: dest, options: .atomic)
            }
            return
        }
        if PropertyListSerialization.propertyList(state, isValidFor: .binary),
           let plistData = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) {
            diskQueue.async {
                try? plistData.write(to: dest, options: .atomic)
            }
        }
    }

    private func stateFileURL(for tabID: UUID) -> URL {
        statesDirectory.appendingPathComponent("\(tabID.uuidString).state")
    }

    // MARK: - UserScripts

    /// Adds ONLY APIs that iPadOS 15 WebKit lacks, and only when they are really missing (feature-detected).
    /// Modern web apps (ChatGPT, Google, Next.js sites) throw on these and show their own error screen.
    /// Nothing here pretends a capability exists that it cannot honour: Notification reports "denied".
    private static func makeCompatPolyfillScript() -> WKUserScript {
        let js = """
        (function() {
            if (window.__novaCompat) return;
            window.__novaCompat = true;
            function def(obj, name, fn) {
                try {
                    if (obj && typeof obj[name] === 'undefined') {
                        Object.defineProperty(obj, name, { value: fn, writable: true, configurable: true });
                    }
                } catch (e) {}
            }
            try {
                if (typeof AbortSignal !== 'undefined') {
                    def(AbortSignal, 'timeout', function(ms) {
                        var c = new AbortController();
                        setTimeout(function() {
                            try { c.abort(new DOMException('signal timed out', 'TimeoutError')); } catch (e) { c.abort(); }
                        }, ms);
                        return c.signal;
                    });
                    def(AbortSignal, 'any', function(signals) {
                        var c = new AbortController();
                        var list = Array.prototype.slice.call(signals || []);
                        for (var i = 0; i < list.length; i++) {
                            if (list[i].aborted) { c.abort(list[i].reason); return c.signal; }
                            list[i].addEventListener('abort', (function(s) { return function() { c.abort(s.reason); }; })(list[i]), { once: true });
                        }
                        return c.signal;
                    });
                }
            } catch (e) {}
            try {
                def(Array.prototype, 'toSorted', function(fn) { return this.slice().sort(fn); });
                def(Array.prototype, 'toReversed', function() { return this.slice().reverse(); });
                def(Array.prototype, 'toSpliced', function() { var a = this.slice(); a.splice.apply(a, arguments); return a; });
                def(Array.prototype, 'with', function(i, v) { var a = this.slice(); var n = i < 0 ? a.length + i : i; if (n < 0 || n >= a.length) throw new RangeError('Invalid index'); a[n] = v; return a; });
                def(Promise, 'withResolvers', function() {
                    var resolve, reject;
                    var promise = new Promise(function(res, rej) { resolve = res; reject = rej; });
                    return { promise: promise, resolve: resolve, reject: reject };
                });
                def(Object, 'groupBy', function(items, cb) {
                    var out = Object.create(null); var i = 0;
                    for (var it of items) { var k = cb(it, i++); (out[k] = out[k] || []).push(it); }
                    return out;
                });
                if (typeof URL !== 'undefined') {
                    def(URL, 'canParse', function(u, b) { try { new URL(u, b); return true; } catch (e) { return false; } });
                }
            } catch (e) {}
            try {
                if (typeof window.requestIdleCallback === 'undefined') {
                    window.requestIdleCallback = function(cb, opts) {
                        var start = Date.now();
                        return setTimeout(function() {
                            cb({ didTimeout: false, timeRemaining: function() { return Math.max(0, 50 - (Date.now() - start)); } });
                        }, 1);
                    };
                    window.cancelIdleCallback = function(id) { clearTimeout(id); };
                }
            } catch (e) {}
            try {
                // WKWebView has no Notification API. Web apps that read Notification.permission without a guard crash.
                if (typeof window.Notification === 'undefined') {
                    var N = function() { throw new TypeError('Notifications are not supported'); };
                    N.permission = 'denied';
                    N.maxActions = 0;
                    N.requestPermission = function(cb) { if (typeof cb === 'function') { try { cb('denied'); } catch (e) {} } return Promise.resolve('denied'); };
                    Object.defineProperty(window, 'Notification', { value: N, writable: true, configurable: true });
                }
            } catch (e) {}
            try {
                // Safari before 18 cannot iterate streams with for-await; streaming chat/AI sites rely on it.
                if (typeof ReadableStream !== 'undefined' && typeof Symbol !== 'undefined' && Symbol.asyncIterator
                    && !ReadableStream.prototype[Symbol.asyncIterator]) {
                    var iter = function() {
                        var reader = this.getReader();
                        var it = {
                            next: function() { return reader.read(); },
                            return: function() { try { reader.releaseLock(); } catch (e) {} return Promise.resolve({ done: true, value: undefined }); }
                        };
                        it[Symbol.asyncIterator] = function() { return it; };
                        return it;
                    };
                    Object.defineProperty(ReadableStream.prototype, Symbol.asyncIterator, { value: iter, writable: true, configurable: true });
                    if (!ReadableStream.prototype.values) {
                        Object.defineProperty(ReadableStream.prototype, 'values', { value: iter, writable: true, configurable: true });
                    }
                }
            } catch (e) {}
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// Removes the ad fields from YouTube's own player/next responses before the player reads them
    /// (the "json-prune" technique). Unlike hiding elements or fast-forwarding ads, the ad is never scheduled.
    /// Only known ad keys are deleted; if anything throws, the original response is returned untouched.
    private static func makeYouTubeAdPruneScript() -> WKUserScript {
        let js = """
        (function() {
            try {
                var h = (location.hostname || '').toLowerCase();
                var isYT = h === 'youtube.com' || h.endsWith('.youtube.com') || h === 'youtube-nocookie.com' || h.endsWith('.youtube-nocookie.com');
                if (!isYT || window.__novaYTPrune) return;
                window.__novaYTPrune = true;

                var KEYS = ['adPlacements', 'playerAds', 'adSlots'];
                function prune(o, depth) {
                    try {
                        if (!o || typeof o !== 'object' || depth > 3) return o;
                        for (var i = 0; i < KEYS.length; i++) {
                            if (Object.prototype.hasOwnProperty.call(o, KEYS[i])) {
                                try { delete o[KEYS[i]]; } catch (e) { o[KEYS[i]] = undefined; }
                            }
                        }
                        if (o.playerResponse) prune(o.playerResponse, depth + 1);
                        if (o.response) prune(o.response, depth + 1);
                        if (Array.isArray(o)) { for (var j = 0; j < o.length && j < 6; j++) prune(o[j], depth + 1); }
                    } catch (e) {}
                    return o;
                }

                var initial;
                try {
                    Object.defineProperty(window, 'ytInitialPlayerResponse', {
                        configurable: true,
                        get: function() { return initial; },
                        set: function(v) { initial = prune(v, 0); }
                    });
                } catch (e) {}

                var origFetch = window.fetch;
                if (typeof origFetch === 'function') {
                    window.fetch = function(input) {
                        var p = origFetch.apply(this, arguments);
                        var url = '';
                        try { url = (typeof input === 'string') ? input : ((input && input.url) || ''); } catch (e) {}
                        if (url.indexOf('/youtubei/v1/player') === -1 && url.indexOf('/youtubei/v1/next') === -1
                            && url.indexOf('/youtubei/v1/reel/reel_item_watch') === -1 && url.indexOf('/youtubei/v1/get_watch') === -1) {
                            return p;
                        }
                        return p.then(function(res) {
                            try {
                                if (!res || !res.ok) return res;
                                return res.clone().json().then(function(json) {
                                    prune(json, 0);
                                    var headers = new Headers(res.headers);
                                    headers.delete('content-length');
                                    headers.delete('content-encoding');
                                    var out = new Response(JSON.stringify(json), { status: res.status, statusText: res.statusText, headers: headers });
                                    try { Object.defineProperty(out, 'url', { value: res.url }); } catch (e) {}
                                    return out;
                                }).catch(function() { return res; });
                            } catch (e) { return res; }
                        });
                    };
                }
            } catch (e) {}
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    private static func makeJSErrorMonitorScript() -> WKUserScript {
        let js = """
        (function() {
            if (window.top !== window.self) return;
            if (window.__novaJSErrorHooked) return;
            window.__novaJSErrorHooked = true;
            window.__novaJSErrors = [];

            function cleanURL(raw) {
                if (!raw || typeof raw !== 'string') return '';
                return raw.split('?')[0].split('#')[0].slice(0, 180);
            }

            function pushError(type, message, source, line) {
                try {
                    var entry = {
                        type: String(type || 'error').slice(0, 40),
                        message: String(message || 'Error JavaScript').slice(0, 240),
                        source: cleanURL(source),
                        line: Number(line) || 0
                    };
                    if (window.__novaJSErrors.length >= 30) {
                        window.__novaJSErrors.shift();
                    }
                    window.__novaJSErrors.push(entry);
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novaJSError) {
                        window.webkit.messageHandlers.novaJSError.postMessage(entry);
                    }
                } catch (e) {}
            }

            window.addEventListener('error', function(event) {
                var msg = event.message || (event.error && event.error.message) || 'Script error';
                var name = (event.error && event.error.name) ? String(event.error.name) : 'error';
                if (msg && event.error && event.error.name && msg.indexOf(event.error.name) === -1) {
                    msg = event.error.name + ': ' + msg;
                }
                pushError(name, msg, event.filename || location.href, event.lineno || 0);
            }, true);

            window.addEventListener('unhandledrejection', function(event) {
                var reason = event && event.reason;
                var msg = '';
                var name = 'unhandledrejection';
                if (reason && typeof reason === 'object') {
                    if (reason.name) name = String(reason.name);
                    msg = reason.message ? (name + ': ' + reason.message) : String(reason);
                } else {
                    msg = String(reason || 'Unhandled promise rejection');
                }
                pushError(name, msg, location.href, 0);
            }, true);
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    private static func makeVideoAndFullscreenEarlyScript(enableBlobDownloadCapture: Bool) -> WKUserScript {
        let blobCaptureFlag = enableBlobDownloadCapture ? "true" : "false"
        let js = """
        (function() {
            if (window.__novaVideoEarly) return;
            window.__novaVideoEarly = true;

            function isSensitiveEarlyHost() {
                var h = (location.hostname || '').toLowerCase();
                var list = [
                    'accounts.google.com', 'accounts.youtube.com', 'myaccount.google.com',
                    'appleid.apple.com', 'idmsa.apple.com', 'login.microsoftonline.com',
                    'login.live.com', 'login.microsoft.com',
                    'auth.openai.com', 'auth0.openai.com', 'auth0.com',
                    'challenges.cloudflare.com', 'turnstile.cloudflare.com',
                    'recaptcha.net', 'hcaptcha.com',
                    'chatgpt.com', 'chat.openai.com', 'drive.google.com', 'docs.google.com'
                ];
                for (var i = 0; i < list.length; i++) {
                    if (h === list[i] || h.endsWith('.' + list[i])) return true;
                }
                return false;
            }
            var isPopupOrAuthContext = false;
            try {
                isPopupOrAuthContext = !!window.opener
                    || /auth|oauth|login|signin/i.test(window.name || '')
                    || /\\/(oauth|authorize|signin|login|auth)\\b/i.test(location.pathname || '');
            } catch (e) {}
            var skipPrototypeOverrides = isSensitiveEarlyHost() || isPopupOrAuthContext;

            try {
                if (\(blobCaptureFlag) && window.top === window.self && !skipPrototypeOverrides) {
                    var blobRegistry = new Map();
                    var trackedBytes = 0;
                    var maxTrackedTotalBytes = 64 * 1024 * 1024;
                    var origCreateObjectURL = URL.createObjectURL;
                    var origRevokeObjectURL = URL.revokeObjectURL;

                    function evictOldestBlob() {
                        var oldestKey = blobRegistry.keys().next().value;
                        if (oldestKey === undefined) return;
                        var entry = blobRegistry.get(oldestKey);
                        blobRegistry.delete(oldestKey);
                        if (entry && entry.size) {
                            trackedBytes = Math.max(0, trackedBytes - entry.size);
                        }
                    }

                    if (typeof origCreateObjectURL === 'function') {
                        URL.createObjectURL = function(obj) {
                            var url = origCreateObjectURL.apply(this, arguments);
                            try {
                                if (typeof url === 'string' && obj instanceof Blob) {
                                    var size = Number(obj.size) || 0;
                                    if (size <= maxTrackedTotalBytes) {
                                        while (blobRegistry.size >= 16 || (trackedBytes + size > maxTrackedTotalBytes && blobRegistry.size > 0)) {
                                            evictOldestBlob();
                                        }
                                        blobRegistry.set(url, { blob: obj, size: size });
                                        trackedBytes += size;
                                    }
                                }
                            } catch (e) {}
                            return url;
                        };
                    }
                    if (typeof origRevokeObjectURL === 'function') {
                        URL.revokeObjectURL = function(url) {
                            try {
                                var entry = blobRegistry.get(url);
                                if (entry) {
                                    blobRegistry.delete(url);
                                    trackedBytes = Math.max(0, trackedBytes - (entry.size || 0));
                                }
                            } catch (e) {}
                            return origRevokeObjectURL.apply(this, arguments);
                        };
                    }
                    window.__novaGetTrackedBlob = function(url) {
                        var entry = blobRegistry.get(url);
                        return entry ? entry.blob : null;
                    };

                    var origAnchorClick = HTMLAnchorElement.prototype.click;
                    HTMLAnchorElement.prototype.click = function() {
                        try {
                            var href = this.getAttribute ? this.getAttribute('href') : this.href;
                            if (href && typeof href === 'string' && href.indexOf('blob:') === 0) {
                                var dlName = (this.getAttribute && this.getAttribute('download')) || this.download || 'archivo';
                                if (typeof window.__novaStreamBlobURL === 'function') {
                                    window.__novaStreamBlobURL(href, dlName);
                                    return;
                                }
                            }
                        } catch (e) {}
                        return origAnchorClick.apply(this, arguments);
                    };
                }
            } catch (e) {}

            try {
                if (!skipPrototypeOverrides && typeof Document !== 'undefined') {
                    if (!document.fullscreenEnabled) {
                        Object.defineProperty(Document.prototype, 'fullscreenEnabled', {
                            get: function() { return true; },
                            configurable: true
                        });
                    }
                    if (!document.webkitFullscreenEnabled) {
                        Object.defineProperty(Document.prototype, 'webkitFullscreenEnabled', {
                            get: function() { return true; },
                            configurable: true
                        });
                    }
                }
            } catch (e) {}

            function findBestVideo(root) {
                var base = root && root.tagName === 'VIDEO' ? root : null;
                if (base) return base;
                var scope = (root && root.querySelectorAll) ? root : document;
                var videos = scope.querySelectorAll('video');
                if (!videos || videos.length === 0) {
                    videos = document.querySelectorAll('video');
                }
                var best = null;
                var bestScore = -1;
                var vw = window.innerWidth || 1024;
                var vh = window.innerHeight || 768;
                for (var i = 0; i < videos.length; i++) {
                    var v = videos[i];
                    var rect = v.getBoundingClientRect();
                    var visible = rect.width > 40 && rect.height > 40 && rect.bottom > 0 && rect.right > 0 && rect.top < vh && rect.left < vw;
                    var area = visible ? (rect.width * rect.height) : 0;
                    var score = (visible ? 100000000 : 0) + (!v.paused ? 10000000 : 0) + (v.readyState > 0 ? 100000 : 0) + area;
                    if (score > bestScore) {
                        bestScore = score;
                        best = v;
                    }
                }
                return best;
            }
            window.__novaFindBestVideo = findBestVideo;

            var origReqFS = Element.prototype.requestFullscreen || Element.prototype.webkitRequestFullscreen;

            function findVideoInside(target) {
                try {
                    if (!target) return null;
                    if (target.tagName === 'VIDEO') return target;
                    if (!target.querySelectorAll) return null;
                    var vids = target.querySelectorAll('video');
                    var best = null, bestArea = 0;
                    for (var i = 0; i < vids.length; i++) {
                        var r = vids[i].getBoundingClientRect();
                        var area = r.width * r.height;
                        if (area > bestArea) { bestArea = area; best = vids[i]; }
                    }
                    return best;
                } catch (e) { return null; }
            }

            // The video must be the main content of the element asking for fullscreen (a player container),
            // not a page that merely has a small video somewhere.
            function videoDominates(video, target) {
                try {
                    if (target === video) return true;
                    var vr = video.getBoundingClientRect();
                    var tr = target.getBoundingClientRect();
                    var tArea = Math.max(1, tr.width * tr.height);
                    return (vr.width * vr.height) >= (0.4 * tArea) && vr.width > 120;
                } catch (e) { return false; }
            }

            function watchNativeFullscreenExit(v) {
                try {
                    if (v.__novaFSWatch) return;
                    v.__novaFSWatch = true;
                    v.addEventListener('webkitendfullscreen', function() {
                        // Leaving the iOS player pauses the element; resume it if it was playing.
                        if (v.__novaWasPlayingFS && v.paused) {
                            try { var p = v.play(); if (p && p.catch) p.catch(function() {}); } catch (e) {}
                        }
                        v.__novaWasPlayingFS = false;
                    });
                } catch (e) {}
            }

            function novaEnterFullscreen() {
                var target = this;

                // Prefer the native iOS player (PiP, AirPlay, system controls, smooth rotation) whenever the
                // element is a video player. Sites keep their own fullscreen button; only the target changes.
                var inner = findVideoInside(target);
                if (inner && typeof inner.webkitEnterFullscreen === 'function' && inner.webkitSupportsFullscreen !== false
                    && videoDominates(inner, target)) {
                    try {
                        inner.__novaWasPlayingFS = !inner.paused;
                        watchNativeFullscreenExit(inner);
                        inner.webkitEnterFullscreen();
                        return Promise.resolve();
                    } catch (err) {}
                }

                if (typeof origReqFS === 'function') {
                    try {
                        var res = origReqFS.apply(target, arguments);
                        if (res && typeof res.catch === 'function') {
                            return res.catch(function() {
                                var v = findBestVideo(target);
                                if (v && typeof v.webkitEnterFullscreen === 'function') {
                                    v.webkitEnterFullscreen();
                                }
                            });
                        }
                        return res;
                    } catch (e) {}
                }

                var video = findBestVideo(target);
                if (video && typeof video.webkitEnterFullscreen === 'function' && video.webkitSupportsFullscreen !== false) {
                    try {
                        video.webkitEnterFullscreen();
                        return Promise.resolve();
                    } catch (err2) {}
                }
                return Promise.resolve();
            }

            try {
                if (!skipPrototypeOverrides) {
                    Element.prototype.requestFullscreen = novaEnterFullscreen;
                    Element.prototype.webkitRequestFullscreen = novaEnterFullscreen;
                }
            } catch (e) {}

            window.__novaEnterVideoFullscreen = function() {
                var v = findBestVideo(document);
                if (!v) return false;
                if (typeof v.webkitEnterFullscreen === 'function') {
                    try {
                        v.webkitEnterFullscreen();
                        return true;
                    } catch (e) {}
                }
                if (typeof v.requestFullscreen === 'function') {
                    v.requestFullscreen();
                    return true;
                }
                return false;
            };

            window.__novaEnterPictureInPicture = function() {
                var v = findBestVideo(document);
                if (!v) return false;
                try {
                    v.playsInline = true;
                    if (v.paused && typeof v.play === 'function') {
                        try { v.play(); } catch (err) {}
                    }
                    if (typeof v.webkitSetPresentationMode === 'function') {
                        var supported = (typeof v.webkitSupportsPresentationMode === 'function')
                            ? v.webkitSupportsPresentationMode('picture-in-picture')
                            : true;
                        if (supported) {
                            var next = (v.webkitPresentationMode === 'picture-in-picture') ? 'inline' : 'picture-in-picture';
                            v.webkitSetPresentationMode(next);
                            return true;
                        }
                    }
                    if (document.pictureInPictureElement && typeof document.exitPictureInPicture === 'function') {
                        document.exitPictureInPicture();
                        return true;
                    }
                    if (typeof v.requestPictureInPicture === 'function') {
                        v.requestPictureInPicture();
                        return true;
                    }
                } catch (e) {}
                return false;
            };

            window.__novaCapturePlayingVideos = function() {
                try {
                    var videos = document.querySelectorAll('video');
                    var playingIndices = [];
                    for (var i = 0; i < videos.length; i++) {
                        var v = videos[i];
                        if (!v.paused && !v.ended && v.readyState > 0) {
                            playingIndices.push(i);
                        }
                    }
                    window.__novaWasPlaying = playingIndices;
                    return playingIndices.length > 0;
                } catch (e) {
                    window.__novaWasPlaying = [];
                    return false;
                }
            };

            window.__novaRecoverActiveVideo = function() {
                try {
                    var indices = Array.isArray(window.__novaWasPlaying) ? window.__novaWasPlaying : [];
                    window.__novaWasPlaying = [];
                    if (indices.length === 0) return false;
                    var videos = document.querySelectorAll('video');
                    var recovered = false;
                    for (var k = 0; k < indices.length; k++) {
                        var idx = indices[k];
                        var v = videos[idx];
                        if (!v) continue;
                        v.playsInline = true;
                        if (v.readyState === 0 && v.error && typeof v.load === 'function') {
                            v.load();
                        }
                        if (v.paused && !v.ended && typeof v.play === 'function') {
                            var p = v.play();
                            if (p && typeof p.catch === 'function') p.catch(function() {});
                            recovered = true;
                        } else if (!v.paused && !v.ended && v.readyState >= 1) {
                            try {
                                v.currentTime = v.currentTime;
                                recovered = true;
                            } catch (err) {}
                        }
                    }
                    return recovered;
                } catch (e) {
                    return false;
                }
            };

            window.addEventListener('orientationchange', function() {
                setTimeout(function() {
                    try {
                        window.dispatchEvent(new Event('resize'));
                    } catch (e) {}
                }, 90);
            }, { passive: true });
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    private static func makeShieldAndVideoEndScript(settings: BrowserSettings) -> WKUserScript {
        let perfFlag = settings.videoPerformanceMode ? "true" : "false"
        let ytFlag = settings.enableYouTubeScripts ? "true" : "false"
        let dynTransFlag = settings.enableDynamicTranslator ? "true" : "false"
        let blobFlag = settings.enableBlobDownloadCapture ? "true" : "false"
        let pwdFlag = settings.enablePasswordAutofill ? "true" : "false"
        let adBlockFlag = settings.adBlockerEnabled ? "true" : "false"
        let darkJS = forceDarkModeToggleJS(enabled: settings.forceDarkWebPages)
        let js = """
        (function() {
            if (window.__novaShieldInjected) return;
            window.__novaShieldInjected = true;
            window.__novaFlags = {
                youtubeScripts: \(ytFlag),
                dynamicTranslator: \(dynTransFlag),
                blobCapture: \(blobFlag),
                passwordAutofill: \(pwdFlag),
                adBlocker: \(adBlockFlag)
            };

            var isTopFrame = (window.top === window.self);
            var isPopupWindow = false;
            try {
                isPopupWindow = !!window.opener
                    || /auth|oauth|login|signin/i.test(window.name || '')
                    || /\\/(oauth|authorize|signin|login|auth)\\b/i.test(location.pathname || '');
            } catch (e) {}
            if (isPopupWindow) {
                return;
            }
            if (!isTopFrame && !document.querySelector('video')) {
                document.addEventListener('loadedmetadata', function() {
                    try {
                        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novaVideo) {
                            window.webkit.messageHandlers.novaVideo.postMessage({ hasVideo: true, directURL: null });
                        }
                    } catch (e) {}
                }, { capture: true, once: true });
                return;
            }

            function postTracker(count) {
                try {
                    if (count > 0 && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novaTracker) {
                        window.webkit.messageHandlers.novaTracker.postMessage({ type: 'blocked', count: count });
                    }
                } catch (e) {}
            }

            function reportVideoState() {
                try {
                    if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.novaVideo) return;
                    var videos = document.querySelectorAll('video');
                    var hasVideo = videos.length > 0;
                    var directURL = null;
                    for (var i = 0; i < videos.length; i++) {
                        var v = videos[i];
                        var src = v.currentSrc || v.src || '';
                        if (!src) {
                            var sourceEl = v.querySelector('source[src]');
                            if (sourceEl) src = sourceEl.src || '';
                        }
                        if (src && src.indexOf('http') === 0 && src.indexOf('blob:') !== 0) {
                            var lower = src.toLowerCase();
                            if (lower.indexOf('.mp4') !== -1 || lower.indexOf('.m4v') !== -1 || lower.indexOf('.mov') !== -1 || lower.indexOf('.webm') !== -1 || lower.indexOf('mime=video') !== -1) {
                                directURL = src;
                                break;
                            }
                        }
                    }
                    window.webkit.messageHandlers.novaVideo.postMessage({
                        hasVideo: hasVideo,
                        directURL: directURL
                    });
                } catch (e) {}
            }

            var host = (location.hostname || '').toLowerCase();
            var sensitiveEndHosts = [
                'accounts.google.com', 'accounts.youtube.com', 'myaccount.google.com',
                'appleid.apple.com', 'idmsa.apple.com', 'login.microsoftonline.com',
                'login.live.com', 'login.microsoft.com',
                'auth.openai.com', 'auth0.openai.com', 'auth0.com',
                'challenges.cloudflare.com', 'turnstile.cloudflare.com',
                'recaptcha.net', 'hcaptcha.com',
                'chatgpt.com', 'chat.openai.com', 'drive.google.com', 'docs.google.com'
            ];
            var isSensitiveHost = false;
            for (var sIdx = 0; sIdx < sensitiveEndHosts.length; sIdx++) {
                if (host === sensitiveEndHosts[sIdx] || host.endsWith('.' + sensitiveEndHosts[sIdx])) {
                    isSensitiveHost = true;
                    break;
                }
            }
            var isGoogleSearch = isTopFrame
                && /(^|\\.)google\\.[a-z.]+$/i.test(host)
                && !/^(drive|docs|accounts|myaccount|mail|calendar|meet|sheets|slides|forms|admin|console|cloud|workspace|play|maps|translate)\\.google\\./i.test(host);

            if (isGoogleSearch && !document.getElementById('brisavio-google-portrait-css')) {
                var gpStyle = document.createElement('style');
                gpStyle.id = 'brisavio-google-portrait-css';
                gpStyle.textContent = [
                    '@media (max-width: 920px) {',
                    '  html, body { max-width: 100% !important; overflow-x: hidden !important; box-sizing: border-box !important; }',
                    '  #searchform, #topabar, #appbar, #cnt, #rcnt, #center_col, #main, #botstuff, #footcnt {',
                    '    max-width: 100% !important; width: auto !important; min-width: 0 !important;',
                    '    margin-left: 0 !important; margin-right: 0 !important; box-sizing: border-box !important;',
                    '  }',
                    '  #rcnt, #center_col, #topabar { padding-left: 14px !important; padding-right: 14px !important; }',
                    '}'
                ].join('\\n');
                (document.head || document.documentElement).appendChild(gpStyle);
            }

            var isYouTube = \(ytFlag) && (host === 'www.youtube.com' || host === 'm.youtube.com' || host === 'youtube.com') && isTopFrame;

            if (\(perfFlag) && isYouTube) {
                var style = document.createElement('style');
                style.id = 'nova-perf-css';
                style.textContent = [
                    '#cinematics, #cinematics-container, ytd-watch-flexy #cinematics, #ambient-container, .ytp-ce-element, ytd-moving-thumbnail-renderer {',
                    '  display: none !important;',
                    '}',
                    'ytd-app, ytm-app, #masthead-container, tp-yt-app-drawer, .mobile-topbar-header {',
                    '  backdrop-filter: none !important; -webkit-backdrop-filter: none !important;',
                    '}'
                ].join('\\n');
                (document.head || document.documentElement).appendChild(style);
            }

            var observedShortsObservers = [];
            function pruneDisconnectedShortsObservers() {
                for (var i = observedShortsObservers.length - 1; i >= 0; i--) {
                    var item = observedShortsObservers[i];
                    if (!item || !item.el || !item.el.isConnected) {
                        if (item && item.obs) {
                            try { item.obs.disconnect(); } catch (e) {}
                        }
                        observedShortsObservers.splice(i, 1);
                    }
                }
            }

            function hasObservedShortsPlayer(el) {
                for (var i = 0; i < observedShortsObservers.length; i++) {
                    if (observedShortsObservers[i].el === el) return true;
                }
                return false;
            }

            function keepShortsControlsVisible() {
                if (!isYouTube) return;
                var path = (location.pathname || '/').toLowerCase();
                if (path.indexOf('/shorts') !== 0) {
                    if (observedShortsObservers.length > 0) {
                        for (var k = 0; k < observedShortsObservers.length; k++) {
                            try { observedShortsObservers[k].obs.disconnect(); } catch (e) {}
                        }
                        observedShortsObservers = [];
                    }
                    return;
                }
                try {
                    pruneDisconnectedShortsObservers();
                    var players = document.querySelectorAll('ytd-shorts .html5-video-player, ytm-shorts-player, #shorts-player, .html5-video-player');
                    for (var i = 0; i < players.length; i++) {
                        var p = players[i];
                        if (p.classList && p.classList.contains('ytp-autohide')) {
                            p.classList.remove('ytp-autohide');
                        }
                        if (!hasObservedShortsPlayer(p) && observedShortsObservers.length < 6 && typeof MutationObserver === 'function') {
                            (function(targetPlayer) {
                                var obs = new MutationObserver(function() {
                                    if ((location.pathname || '/').toLowerCase().indexOf('/shorts') === 0 &&
                                        targetPlayer.isConnected &&
                                        targetPlayer.classList && targetPlayer.classList.contains('ytp-autohide')) {
                                        targetPlayer.classList.remove('ytp-autohide');
                                    }
                                });
                                obs.observe(targetPlayer, { attributes: true, attributeFilter: ['class'] });
                                observedShortsObservers.push({ el: targetPlayer, obs: obs });
                            })(p);
                        }
                    }
                    var closeBtns = document.querySelectorAll('ytd-engagement-panel-title-header-renderer #visibility-button, ytm-engagement-panel-title-header-renderer button, ytd-engagement-panel-section-list-renderer button[aria-label*="Cerrar"], ytd-engagement-panel-section-list-renderer button[aria-label*="Close"]');
                    for (var j = 0; j < closeBtns.length; j++) {
                        closeBtns[j].style.setProperty('visibility', 'visible', 'important');
                        closeBtns[j].style.setProperty('opacity', '1', 'important');
                        closeBtns[j].style.setProperty('pointer-events', 'auto', 'important');
                    }
                } catch (e) {}
            }

            function optimizeShortsPlayback() {
                if (!isYouTube) return;
                var path = (location.pathname || '/').toLowerCase();
                if (path.indexOf('/shorts') !== 0) return;
                try {
                    keepShortsControlsVisible();
                    var videos = document.querySelectorAll('video');
                    var vh = window.innerHeight || 768;
                    var vw = window.innerWidth || 1024;
                    var activeVideo = null;
                    var bestVisibleArea = 0;

                    for (var i = 0; i < videos.length; i++) {
                        var v = videos[i];
                        var rect = v.getBoundingClientRect();
                        var visH = Math.max(0, Math.min(rect.bottom, vh) - Math.max(rect.top, 0));
                        var visW = Math.max(0, Math.min(rect.right, vw) - Math.max(rect.left, 0));
                        var area = visH * visW;
                        if (area > bestVisibleArea) {
                            bestVisibleArea = area;
                            activeVideo = v;
                        }
                    }

                    if (activeVideo) {
                        activeVideo.playsInline = true;
                        if (activeVideo.readyState >= 2 && activeVideo.videoWidth === 0) {
                            try {
                                var t = activeVideo.currentTime;
                                activeVideo.currentTime = t;
                            } catch (e) {}
                        }
                    }

                    // Pause off-screen Shorts videos so the A8X hardware decoder stays synchronized on the visible reel
                    for (var j = 0; j < videos.length; j++) {
                        var candidate = videos[j];
                        if (candidate !== activeVideo) {
                            var cRect = candidate.getBoundingClientRect();
                            var offScreen = cRect.bottom <= 0 || cRect.top >= vh;
                            if (offScreen && !candidate.paused) {
                                candidate.pause();
                            }
                            if (Math.abs(cRect.top) > vh * 1.8) {
                                candidate.preload = 'metadata';
                            }
                        }
                    }

                    if (activeVideo) {
                        var reel = activeVideo.closest('ytd-reel-video-renderer, ytm-reel-video-renderer, reel-video-renderer');
                        if (reel && reel.querySelector('ytd-ad-slot-renderer, ytm-ad-slot-renderer, ad-slot-renderer')) {
                            var nextBtn = document.querySelector('#navigation-button-down button, button[aria-label*="Siguiente"], button[aria-label*="Next"]');
                            if (nextBtn) {
                                nextBtn.click();
                                postTracker(1);
                            }
                        }
                    }
                } catch (e) {}
            }

            var lastSweepAt = 0;
            function sweepAdContainers(force) {
                if (isSensitiveHost) return;
                if (!(window.__novaFlags && window.__novaFlags.adBlocker)) return;
                var now = Date.now();
                if (!force && (now - lastSweepAt) < 1800) return;
                lastSweepAt = now;

                var selectors = [
                    'ins.adsbygoogle',
                    '[id^="div-gpt-ad"]',
                    '.OUTBRAIN',
                    '.taboola-widget',
                    'ytd-ad-slot-renderer',
                    'ytm-ad-slot-renderer',
                    'ad-slot-renderer',
                    'ytd-promoted-sparkles-web-renderer',
                    'ytd-promoted-video-renderer',
                    'ytm-promoted-video-renderer',
                    'ytd-in-feed-ad-layout-renderer',
                    'ytd-action-companion-ad-renderer',
                    'ytd-player-legacy-desktop-watch-ads-renderer',
                    'ytd-display-ad-renderer',
                    'ytm-promoted-sparkles-web-renderer',
                    '#player-ads',
                    '.ytp-ad-overlay-container',
                    '.ytp-ad-message-container'
                ];
                var count = 0;
                for (var i = 0; i < selectors.length; i++) {
                    var nodes = document.querySelectorAll(selectors[i]);
                    for (var j = 0; j < nodes.length; j++) {
                        var el = nodes[j];
                        if (!el.dataset.novaCounted) {
                            el.dataset.novaCounted = '1';
                            el.style.setProperty('display', 'none', 'important');
                            count++;
                        }
                    }
                }
                if (count > 0) postTracker(count);
            }

            function setupYouTubeAppUI() {
                if (!isYouTube) return;

                if (!document.getElementById('nova-yt-app-css')) {
                    var ytStyle = document.createElement('style');
                    ytStyle.id = 'nova-yt-app-css';
                    ytStyle.textContent = [
                        'ytd-masthead #voice-search-button {',
                        '  display: none !important;',
                        '}',
                        'ytd-masthead #center { max-width: 580px !important; margin: 0 auto !important; }',
                        'html[data-nova-yt-bar="1"] ytd-mini-guide-renderer { display: none !important; }',
                        'html[data-nova-yt-bar="1"] ytd-page-manager { margin-left: 0 !important; padding-bottom: 52px !important; }',
                        'html[data-nova-yt-bar="1"] ytm-app { padding-bottom: 52px !important; }',
                        'html[data-nova-yt-bar="1"] ytm-pivot-bar-renderer { display: none !important; }',
                        'html[data-nova-yt-mode="shorts"], html[data-nova-yt-mode="shorts"] ytd-app { --ytd-masthead-height: 0px !important; --ytd-toolbar-height: 0px !important; }',
                        'html[data-nova-yt-mode="shorts"] ytd-app > #masthead-container, html[data-nova-yt-mode="shorts"] ytd-masthead#masthead, html[data-nova-yt-mode="shorts"] ytm-mobile-topbar-renderer.mobile-topbar-header {',
                        '  display: none !important; height: 0 !important; min-height: 0 !important;',
                        '}',
                        'html[data-nova-yt-mode="shorts"] ytd-page-manager, html[data-nova-yt-mode="shorts"] #page-manager {',
                        '  margin-top: 0 !important; padding-top: 0 !important; padding-bottom: 48px !important;',
                        '}',
                        'html[data-nova-yt-mode="shorts"] .ytp-chrome-top, html[data-nova-yt-mode="shorts"] .ytp-chrome-top-buttons, html[data-nova-yt-mode="shorts"] .ytp-chrome-bottom, html[data-nova-yt-mode="shorts"] .html5-video-player.ytp-autohide .ytp-chrome-top, html[data-nova-yt-mode="shorts"] .html5-video-player.ytp-autohide .ytp-chrome-bottom, html[data-nova-yt-mode="shorts"] ytd-reel-player-header-renderer, html[data-nova-yt-mode="shorts"] #menu-button {',
                        '  opacity: 1 !important; visibility: visible !important; pointer-events: auto !important;',
                        '}',
                        'ytd-engagement-panel-title-header-renderer, ytd-engagement-panel-title-header-renderer #header, ytd-engagement-panel-title-header-renderer #visibility-button, ytm-engagement-panel-title-header-renderer {',
                        '  display: flex !important; visibility: visible !important; opacity: 1 !important;',
                        '}',
                        '#nova-yt-bottom-bar {',
                        '  position: fixed; left: 0; right: 0; bottom: 0; z-index: 500;',
                        '  height: calc(48px + env(safe-area-inset-bottom));',
                        '  padding-bottom: env(safe-area-inset-bottom);',
                        '  display: flex; align-items: center; justify-content: space-around;',
                        '  background: rgba(24, 24, 28, 0.94); color: #f1f5f9;',
                        '  border-top: 0.5px solid rgba(255, 255, 255, 0.14);',
                        '  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;',
                        '  user-select: none; -webkit-user-select: none;',
                        '}',
                        'html:not([dark]):not([data-nova-dark="1"]) #nova-yt-bottom-bar {',
                        '  background: rgba(248, 248, 250, 0.96); color: #0f172a;',
                        '  border-top: 0.5px solid rgba(15, 23, 42, 0.12);',
                        '}',
                        '#nova-yt-bottom-bar.nova-hidden { display: none !important; }',
                        '.nova-yt-tab {',
                        '  flex: 1; height: 48px; border: none; background: transparent; color: inherit;',
                        '  display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 2px;',
                        '  opacity: 0.68; cursor: pointer; padding: 0 6px; -webkit-tap-highlight-color: transparent;',
                        '}',
                        '.nova-yt-tab.active { opacity: 1; color: #ff2d2d; font-weight: 600; }',
                        'html:not([dark]):not([data-nova-dark="1"]) .nova-yt-tab.active { color: #dc2626; }',
                        '.nova-yt-tab svg { width: 20px; height: 20px; display: block; fill: currentColor; }',
                        '.nova-yt-tab span { font-size: 10px; line-height: 12px; letter-spacing: 0.01em; }'
                    ].join('\\n');
                    (document.head || document.documentElement).appendChild(ytStyle);
                }

                function ensureBottomBar() {
                    if (!document.body || document.getElementById('nova-yt-bottom-bar')) return;

                    var bar = document.createElement('nav');
                    bar.id = 'nova-yt-bottom-bar';
                    bar.setAttribute('aria-label', 'Navegación de YouTube');

                    var tabs = [
                        {
                            key: 'home',
                            label: 'Inicio',
                            href: '/',
                            svg: '<svg viewBox="0 0 24 24"><path d="M12 3.2 3 10.4V21h6v-6h6v6h6V10.4L12 3.2z"/></svg>'
                        },
                        {
                            key: 'shorts',
                            label: 'Shorts',
                            href: '/shorts',
                            svg: '<svg viewBox="0 0 24 24"><path d="M16.7 5.2c1.2.7 1.6 2.2.9 3.4l-1.1 1.9 1.4.8c1.2.7 1.6 2.2.9 3.4l-2.6 4.4c-.7 1.2-2.2 1.6-3.4.9l-5.5-3.2c-1.2-.7-1.6-2.2-.9-3.4l1.1-1.9-1.4-.8c-1.2-.7-1.6-2.2-.9-3.4l2.6-4.4c.7-1.2 2.2-1.6 3.4-.9l5.5 3.2zM10 9.5v5l4.5-2.5L10 9.5z"/></svg>'
                        },
                        {
                            key: 'subs',
                            label: 'Suscripciones',
                            href: '/feed/subscriptions',
                            svg: '<svg viewBox="0 0 24 24"><path d="M4 6h16v2H4V6zm2-4h12v2H6V2zm14 8H4c-1.1 0-2 .9-2 2v8c0 1.1.9 2 2 2h16c1.1 0 2-.9 2-2v-8c0-1.1-.9-2-2-2zm-10 9v-6l5.5 3-5.5 3z"/></svg>'
                        },
                        {
                            key: 'you',
                            label: 'Tú',
                            href: '/feed/you',
                            svg: '<svg viewBox="0 0 24 24"><path d="M12 12c2.7 0 4.8-2.1 4.8-4.8S14.7 2.4 12 2.4 7.2 4.5 7.2 7.2 9.3 12 12 12zm0 2.4c-3.2 0-9.6 1.6-9.6 4.8V21h19.2v-1.8c0-3.2-6.4-4.8-9.6-4.8z"/></svg>'
                        }
                    ];

                    function navigateYouTubeSPA(targetHref) {
                        var selectors = [];
                        if (targetHref === '/') {
                            selectors = ['a#endpoint[href="/"]', 'ytd-mini-guide-entry-renderer a[href="/"]', 'a[title="Inicio"]', 'a[title="Home"]'];
                        } else if (targetHref === '/shorts') {
                            selectors = ['a#endpoint[href="/shorts"]', 'ytd-mini-guide-entry-renderer a[title="Shorts"]', 'a[title="Shorts"]'];
                        } else if (targetHref === '/feed/subscriptions') {
                            selectors = ['a#endpoint[href="/feed/subscriptions"]', 'a[title="Suscripciones"]', 'a[title="Subscriptions"]'];
                        } else {
                            selectors = ['a#endpoint[href="/feed/you"]', 'a#endpoint[href="/feed/library"]', 'a[title="Tú"]', 'a[title="You"]'];
                        }
                        for (var i = 0; i < selectors.length; i++) {
                            var link = document.querySelector(selectors[i]);
                            if (link) {
                                link.click();
                                setTimeout(syncYouTubeMode, 120);
                                return;
                            }
                        }
                        location.href = targetHref;
                    }

                    for (var i = 0; i < tabs.length; i++) {
                        (function(t) {
                            var btn = document.createElement('button');
                            btn.type = 'button';
                            btn.className = 'nova-yt-tab';
                            btn.dataset.ytTab = t.key;
                            btn.innerHTML = t.svg + '<span>' + t.label + '</span>';
                            btn.addEventListener('click', function() {
                                navigateYouTubeSPA(t.href);
                            });
                            bar.appendChild(btn);
                        })(tabs[i]);
                    }
                    document.body.appendChild(bar);
                }

                var wasMutedBeforeAd = null;
                var lastAdKey = '';
                var skippedAdKeys = {};
                var observedPlayer = null;
                var playerObserver = null;

                function handleYouTubePlayerAds() {
                    try {
                        var player = document.getElementById('movie_player') || document.querySelector('.html5-video-player');
                        var adShowing = player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'));
                        var adVideo = player ? player.querySelector('video') : null;

                        if (adShowing && adVideo) {
                            if (wasMutedBeforeAd === null) {
                                wasMutedBeforeAd = !!adVideo.muted;
                            }
                            adVideo.muted = true;
                            var adKey = String(Math.round(adVideo.duration || 0)) + ':' + (adVideo.currentSrc || '');
                            if (adKey !== lastAdKey) {
                                lastAdKey = adKey;
                                postTracker(1);
                            }

                            var skipBtn = document.querySelector('.ytp-ad-skip-button, .ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytp-ad-skip-button-container button, .videoAdUiSkipButton');
                            if (skipBtn) {
                                skipBtn.click();
                            } else if (!skippedAdKeys[adKey] && adVideo.readyState >= 2 && isFinite(adVideo.duration) && adVideo.duration > 0.4 && adVideo.duration < 300 && adVideo.currentTime < adVideo.duration - 0.25) {
                                skippedAdKeys[adKey] = true;
                                try {
                                    adVideo.currentTime = Math.max(0, adVideo.duration - 0.12);
                                } catch (err) {}
                            }
                        } else if (wasMutedBeforeAd !== null && adVideo) {
                            adVideo.muted = wasMutedBeforeAd;
                            wasMutedBeforeAd = null;
                            lastAdKey = '';
                        }

                        var overlayClose = document.querySelector('.ytp-ad-overlay-close-button');
                        if (overlayClose) {
                            overlayClose.click();
                            postTracker(1);
                        }
                    } catch (e) {}
                }

                function attachScopedPlayerObserver() {
                    var player = document.getElementById('movie_player') || document.querySelector('.html5-video-player');
                    if (!player || player === observedPlayer) return;
                    if (playerObserver) playerObserver.disconnect();
                    observedPlayer = player;
                    playerObserver = new MutationObserver(handleYouTubePlayerAds);
                    playerObserver.observe(player, {
                        attributes: true,
                        attributeFilter: ['class']
                    });
                    handleYouTubePlayerAds();
                }

                function syncYouTubeMode() {
                    ensureBottomBar();
                    var root = document.documentElement;
                    var path = (location.pathname || '/').toLowerCase();
                    var isShorts = path.indexOf('/shorts') === 0;
                    var isWatch = path.indexOf('/watch') === 0;

                    var mode = isShorts ? 'shorts' : (isWatch ? 'watch' : 'browse');
                    root.setAttribute('data-nova-yt-mode', mode);

                    var bar = document.getElementById('nova-yt-bottom-bar');
                    if (isWatch) {
                        root.removeAttribute('data-nova-yt-bar');
                        if (bar) bar.classList.add('nova-hidden');
                    } else {
                        root.setAttribute('data-nova-yt-bar', '1');
                        if (bar) bar.classList.remove('nova-hidden');
                    }

                    if (bar) {
                        var activeKey = 'home';
                        if (isShorts) activeKey = 'shorts';
                        else if (path.indexOf('/feed/subscriptions') === 0) activeKey = 'subs';
                        else if (path.indexOf('/feed/you') === 0 || path.indexOf('/feed/library') === 0 || path.indexOf('/feed/history') === 0 || path.indexOf('/playlist') === 0) activeKey = 'you';

                        var btns = bar.querySelectorAll('.nova-yt-tab');
                        for (var i = 0; i < btns.length; i++) {
                            if (btns[i].dataset.ytTab === activeKey) {
                                btns[i].classList.add('active');
                            } else {
                                btns[i].classList.remove('active');
                            }
                        }
                    }

                    attachScopedPlayerObserver();
                    sweepAdContainers(false);
                    if (isShorts) {
                        setTimeout(optimizeShortsPlayback, 120);
                    }
                }

                function onYouTubeRouteChange() {
                    syncYouTubeMode();
                    setTimeout(reportVideoState, 260);
                    setTimeout(function() { try { syncShortsURL(); ensureSaveButton(); } catch (e) {} }, 500);
                }

                syncYouTubeMode();
                window.addEventListener('yt-navigate-finish', onYouTubeRouteChange);
                window.addEventListener('yt-page-data-updated', onYouTubeRouteChange);
                window.addEventListener('popstate', onYouTubeRouteChange);
                window.addEventListener('hashchange', onYouTubeRouteChange);

                try {
                    var origPush = history.pushState;
                    history.pushState = function() {
                        var r = origPush.apply(this, arguments);
                        setTimeout(onYouTubeRouteChange, 80);
                        return r;
                    };
                    var origReplace = history.replaceState;
                    history.replaceState = function() {
                        var r = origReplace.apply(this, arguments);
                        setTimeout(onYouTubeRouteChange, 80);
                        return r;
                    };
                } catch (e) {}

                window.addEventListener('scroll', function() {
                    if ((location.pathname || '').toLowerCase().indexOf('/shorts') === 0) {
                        clearTimeout(window.__novaShortsScrollTimer);
                        window.__novaShortsScrollTimer = setTimeout(optimizeShortsPlayback, 120);
                    }
                }, { passive: true });

                function hasOpenYouTubeDialog() {
                    try {
                        var dialogs = document.querySelectorAll('tp-yt-paper-dialog, ytm-bottom-sheet-renderer, .ytm-bottom-sheet-container, yt-sheet-view-model');
                        for (var i = 0; i < dialogs.length; i++) {
                            var d = dialogs[i];
                            if (d.getAttribute('aria-hidden') === 'true') continue;
                            var st = window.getComputedStyle(d);
                            if (st && st.display !== 'none' && st.visibility !== 'hidden') {
                                return true;
                            }
                        }
                    } catch (e) {}
                    return false;
                }

                // ---- Shorts: keep the address (and therefore history / reload) on the short being watched ----
                function currentActiveShortId() {
                    try {
                        var r = document.querySelector('ytd-reel-video-renderer[is-active]');
                        if (!r) return null;
                        var d = r.data || (r.__data && r.__data.data) || null;
                        if (d) {
                            var id = (d.command && d.command.reelWatchEndpoint && d.command.reelWatchEndpoint.videoId)
                                || (d.navigationEndpoint && d.navigationEndpoint.reelWatchEndpoint && d.navigationEndpoint.reelWatchEndpoint.videoId)
                                || d.videoId;
                            if (id) return String(id);
                        }
                        var a = r.querySelector('a[href*="/shorts/"]');
                        if (a) {
                            var href = a.getAttribute('href') || '';
                            var i = href.indexOf('/shorts/');
                            if (i >= 0) {
                                var cand = href.substring(i + 8).split('?')[0].split('&')[0].split('/')[0];
                                if (cand.length >= 6) return cand;
                            }
                        }
                    } catch (e) {}
                    return null;
                }

                function syncShortsURL() {
                    try {
                        var path = location.pathname || '';
                        if (path.indexOf('/shorts/') !== 0) return;
                        var id = currentActiveShortId();
                        if (!id) return;
                        var current = path.substring(8).split('/')[0];
                        if (id !== current) {
                            history.replaceState(history.state, '', '/shorts/' + id);
                        }
                    } catch (e) {}
                }

                if (window.__novaShortsSync) clearInterval(window.__novaShortsSync);
                window.__novaShortsSync = setInterval(function() {
                    if (document.hidden) return;
                    if ((location.pathname || '').indexOf('/shorts/') !== 0) return;
                    syncShortsURL();
                }, 900);

                // ---- Watch page: a visible "Guardar" button right after Like / Dislike ----
                function ytText(el) { return ((el && (el.getAttribute('aria-label') || el.textContent)) || '').toLowerCase(); }
                var SAVE_WORDS = ['guardar', 'save', 'enregistrer', 'salvar', 'speichern', 'salva'];
                function hasSaveWord(t) {
                    for (var i = 0; i < SAVE_WORDS.length; i++) { if (t.indexOf(SAVE_WORDS[i]) !== -1) return true; }
                    return false;
                }

                function openYouTubeSave() {
                    try {
                        // 1) A native Save button, if this layout shows one.
                        var scope = document.querySelector('ytd-watch-metadata') || document.querySelector('ytm-slim-video-action-bar-renderer') || document;
                        var buttons = scope.querySelectorAll('button[aria-label]');
                        for (var i = 0; i < buttons.length; i++) {
                            var b = buttons[i];
                            if (b.closest && b.closest('#nova-yt-save-btn')) continue;
                            if (hasSaveWord(ytText(b)) && (b.offsetParent !== null)) { b.click(); return; }
                        }
                        // 2) Otherwise open the overflow menu and press its "Save" entry.
                        var more = null;
                        for (var k = 0; k < buttons.length; k++) {
                            var t = ytText(buttons[k]);
                            if (t.indexOf('acciones') !== -1 || t.indexOf('more actions') !== -1 || t.indexOf('más') === 0 || t === 'more') { more = buttons[k]; }
                        }
                        if (!more) return;
                        more.click();
                        var tries = 0;
                        var timer = setInterval(function() {
                            tries++;
                            var items = document.querySelectorAll('ytd-menu-service-item-renderer, ytm-menu-service-item-renderer, yt-list-item-view-model, ytd-menu-navigation-item-renderer');
                            for (var n = 0; n < items.length; n++) {
                                var txt = (items[n].textContent || '').toLowerCase();
                                if (hasSaveWord(txt) && items[n].offsetParent !== null) {
                                    clearInterval(timer);
                                    items[n].click();
                                    return;
                                }
                            }
                            if (tries > 15) clearInterval(timer);
                        }, 100);
                    } catch (e) {}
                }

                function ensureSaveButton() {
                    try {
                        var path = (location.pathname || '').toLowerCase();
                        var existing = document.getElementById('nova-yt-save-btn');
                        if (path.indexOf('/watch') !== 0) {
                            if (existing) existing.remove();
                            return;
                        }
                        var like = document.querySelector('ytd-watch-metadata segmented-like-dislike-button-view-model, ytd-watch-metadata ytd-segmented-like-dislike-button-renderer, ytm-slim-video-action-bar-renderer segmented-like-dislike-button-view-model, ytm-segmented-like-dislike-button-renderer, ytm-like-button-renderer');
                        if (!like || !like.parentNode) return;
                        if (existing && existing.previousSibling === like) return;
                        if (existing) existing.remove();
                        var btn = document.createElement('button');
                        btn.id = 'nova-yt-save-btn';
                        btn.type = 'button';
                        btn.setAttribute('aria-label', 'Guardar en una lista');
                        btn.style.cssText = 'display:inline-flex;align-items:center;gap:6px;height:36px;padding:0 14px;margin-left:8px;border:0;border-radius:18px;background:rgba(127,127,127,0.2);color:inherit;font:500 14px/1 Roboto,Arial,sans-serif;cursor:pointer;-webkit-tap-highlight-color:transparent;vertical-align:middle;';
                        btn.innerHTML = '<svg width="20" height="20" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M17 3H7a2 2 0 0 0-2 2v16l7-3 7 3V5a2 2 0 0 0-2-2z"/></svg><span>Guardar</span>';
                        btn.addEventListener('click', function(ev) { ev.preventDefault(); ev.stopPropagation(); openYouTubeSave(); }, true);
                        like.parentNode.insertBefore(btn, like.nextSibling);
                    } catch (e) {}
                }

                var lastHref = location.href;
                if (window.__novaYTInterval) {
                    clearInterval(window.__novaYTInterval);
                }
                window.__novaYTInterval = setInterval(function() {
                    if (!(window.__novaFlags && window.__novaFlags.youtubeScripts)) {
                        clearInterval(window.__novaYTInterval);
                        window.__novaYTInterval = null;
                        return;
                    }
                    if (document.hidden) return;
                    if (location.href !== lastHref) {
                        lastHref = location.href;
                        onYouTubeRouteChange();
                    }
                    if (!hasOpenYouTubeDialog()) {
                        sweepAdContainers(false);
                        attachScopedPlayerObserver();
                        keepShortsControlsVisible();
                        ensureSaveButton();
                    }
                }, 2500);
            }

            if (isYouTube) {
                if (document.body) {
                    setupYouTubeAppUI();
                } else {
                    document.addEventListener('DOMContentLoaded', setupYouTubeAppUI);
                }
            }

            // Scoped blob: [download] link interceptor (chunked 512 KB streaming to Swift FileHandle, 150 MB safe limit)
            function uint8ToBase64(bytes) {
                var binary = '';
                var chunk = 0x8000;
                for (var i = 0; i < bytes.length; i += chunk) {
                    var sub = bytes.subarray(i, Math.min(i + chunk, bytes.length));
                    binary += String.fromCharCode.apply(null, sub);
                }
                return btoa(binary);
            }

            function streamBlobURL(blobURL, filename) {
                var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novaBlobDownload;
                if (!handler) return;
                var token = 'blob_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
                var tracked = (typeof window.__novaGetTrackedBlob === 'function') ? window.__novaGetTrackedBlob(blobURL) : null;
                var blobPromise = tracked ? Promise.resolve(tracked) : fetch(blobURL).then(function(resp) { return resp.blob(); });
                blobPromise.then(function(blob) {
                    var maxBytes = 150 * 1024 * 1024;
                    handler.postMessage({
                        action: 'start',
                        token: token,
                        filename: filename || 'archivo',
                        url: blobURL,
                        totalBytes: blob.size || 0
                    });
                    if ((blob.size || 0) > maxBytes) {
                        return;
                    }
                    var chunkSize = 512 * 1024;
                    var offset = 0;
                    function pumpNext() {
                        if (offset >= blob.size) {
                            handler.postMessage({ action: 'finish', token: token });
                            return;
                        }
                        var slice = blob.slice(offset, Math.min(offset + chunkSize, blob.size));
                        offset += slice.size;
                        var reader = new FileReader();
                        reader.onload = function() {
                            try {
                                var bytes = new Uint8Array(reader.result);
                                handler.postMessage({
                                    action: 'chunk',
                                    token: token,
                                    base64: uint8ToBase64(bytes)
                                });
                                setTimeout(pumpNext, 0);
                            } catch (err) {
                                handler.postMessage({ action: 'error', token: token, message: String(err) });
                            }
                        };
                        reader.onerror = function() {
                            handler.postMessage({ action: 'error', token: token, message: 'No se pudo leer el bloque blob' });
                        };
                        reader.readAsArrayBuffer(slice);
                    }
                    pumpNext();
                }).catch(function(err) {
                    handler.postMessage({ action: 'error', token: token, message: String(err) });
                });
            }
            window.__novaStreamBlobURL = streamBlobURL;

            document.addEventListener('click', function(e) {
                if (!(window.__novaFlags && window.__novaFlags.blobCapture)) return;
                var anchor = e.target && e.target.closest ? e.target.closest('a[href^="blob:"]') : null;
                if (anchor && (anchor.hasAttribute('download') || (anchor.getAttribute('href') || '').indexOf('blob:') === 0)) {
                    var href = anchor.getAttribute('href');
                    if (href && href.indexOf('blob:') === 0) {
                        e.preventDefault();
                        streamBlobURL(href, anchor.getAttribute('download') || 'archivo');
                        return;
                    }
                }
            }, true);

            window.__novaSubmitDriveDownloadIfPresent = function() {
                try {
                    var h = (location.hostname || '').toLowerCase();
                    if (h !== 'drive.google.com' && h !== 'drive.usercontent.google.com') {
                        return false;
                    }
                    if (window.__novaDriveSubmittedURL === location.href) {
                        return false;
                    }
                    var form = document.querySelector('#download-form')
                        || document.querySelector('form[action*="drive.usercontent.google.com/download"]')
                        || document.querySelector('form[action*="/uc"]');
                    if (!form) return false;
                    var hasConfirmInput = !!form.querySelector('input[name="confirm"]');
                    var hasWarningCue = !!document.querySelector('.uc-warning-caption, .uc-name-size, #download-form');
                    if (!hasConfirmInput && !hasWarningCue) {
                        return false;
                    }
                    window.__novaDriveSubmittedURL = location.href;
                    form.submit();
                    return true;
                } catch (e) {
                    return false;
                }
            };

            // Layout & Viewport Diagnostics
            window.__novaCollectDiagnostics = function() {
                try {
                    var docEl = document.documentElement;
                    var body = document.body;
                    var vv = window.visualViewport || {};
                    var metaViewport = document.querySelector('meta[name="viewport"]');
                    var bodyStyle = body ? window.getComputedStyle(body) : null;
                    var docStyle = docEl ? window.getComputedStyle(docEl) : null;
                    var sanitizedOriginPath = (location.origin || '') + (location.pathname || '/');
                    return JSON.stringify({
                        originPath: sanitizedOriginPath,
                        userAgent: navigator.userAgent,
                        innerWidth: window.innerWidth,
                        innerHeight: window.innerHeight,
                        clientWidth: docEl ? docEl.clientWidth : 0,
                        scrollWidth: docEl ? docEl.scrollWidth : 0,
                        scrollX: window.scrollX || window.pageXOffset || 0,
                        scrollY: window.scrollY || window.pageYOffset || 0,
                        visualViewport: {
                            width: vv.width || null,
                            height: vv.height || null,
                            scale: vv.scale || null,
                            offsetLeft: vv.offsetLeft || 0,
                            offsetTop: vv.offsetTop || 0
                        },
                        metaViewport: metaViewport ? metaViewport.getAttribute('content') : null,
                        docOverflowX: docStyle ? docStyle.overflowX : null,
                        jsErrors: Array.isArray(window.__novaJSErrors) ? window.__novaJSErrors : [],
                        bodyMetrics: bodyStyle ? {
                            width: bodyStyle.width,
                            marginLeft: bodyStyle.marginLeft,
                            marginRight: bodyStyle.marginRight,
                            left: bodyStyle.left,
                            transform: bodyStyle.transform
                        } : null
                    }, null, 2);
                } catch (e) {
                    return JSON.stringify({ error: String(e) });
                }
            };

            // Password Manager Detection & Autofill (explicitly skips sensitive auth hosts)
            function isAuthHostname(h) {
                var clean = (h || '').toLowerCase();
                var sensitive = [
                    'accounts.google.com', 'accounts.youtube.com', 'myaccount.google.com',
                    'appleid.apple.com', 'idmsa.apple.com', 'login.microsoftonline.com',
                    'login.live.com', 'login.microsoft.com',
                    'auth.openai.com', 'auth0.openai.com', 'auth0.com', 'chatgpt.com'
                ];
                for (var i = 0; i < sensitive.length; i++) {
                    if (clean === sensitive[i] || clean.endsWith('.' + sensitive[i])) return true;
                }
                return false;
            }

            function findUsernameForPassword(pwdInput) {
                var scope = pwdInput.form || pwdInput.closest('div, section, main') || document;
                var candidates = scope.querySelectorAll('input[type="email"], input[autocomplete="username"], input[autocomplete="email"], input[name*="user" i], input[name*="email" i], input[name*="login" i], input[type="text"]');
                for (var i = 0; i < candidates.length; i++) {
                    var c = candidates[i];
                    if (c === pwdInput) continue;
                    var val = (c.value || '').trim();
                    if (val.length > 0 && c.type !== 'hidden' && !c.disabled) {
                        return val;
                    }
                }
                return '';
            }

            function emitSaveCredential(pwdInput) {
                try {
                    if (!(window.__novaFlags && window.__novaFlags.passwordAutofill)) return;
                    if (!pwdInput || !pwdInput.value || pwdInput.value.length < 1) return;
                    var host = (location.hostname || '').toLowerCase();
                    if (!host || isAuthHostname(host)) return;
                    var username = findUsernameForPassword(pwdInput);
                    if (!username) return;
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novaPageEvent) {
                        window.webkit.messageHandlers.novaPageEvent.postMessage({
                            type: 'saveCredentialPrompt',
                            domain: host,
                            username: username,
                            password: pwdInput.value
                        });
                    }
                } catch (e) {}
            }

            document.addEventListener('submit', function(e) {
                if (!(window.__novaFlags && window.__novaFlags.passwordAutofill)) return;
                var form = e.target;
                if (!form || !form.querySelector) return;
                var pwd = form.querySelector('input[type="password"]');
                if (pwd) emitSaveCredential(pwd);
            }, true);

            document.addEventListener('click', function(e) {
                if (window.__novaFlags && window.__novaFlags.passwordAutofill) {
                    var submitBtn = e.target && e.target.closest ? e.target.closest('button[type="submit"], input[type="submit"], button[id*="login" i], button[id*="signin" i], button[name*="login" i]') : null;
                    if (submitBtn) {
                        var scope = submitBtn.form || submitBtn.closest('div, section, main') || document;
                        var pwd = scope.querySelector('input[type="password"]');
                        if (pwd && pwd.value) emitSaveCredential(pwd);
                    }
                }

                var fsBtn = e.target && e.target.closest ? e.target.closest('.ytp-fullscreen-button, .fullscreen-icon, .ytm-fullscreen-button, button[aria-label*="Pantalla completa"], button[aria-label*="pantalla completa"], button[aria-label*="Full screen"], button[aria-label*="Fullscreen"]') : null;
                if (fsBtn) {
                    setTimeout(function() {
                        var inFS = !!(document.fullscreenElement || document.webkitFullscreenElement);
                        if (!inFS && typeof window.__novaEnterVideoFullscreen === 'function') {
                            window.__novaEnterVideoFullscreen();
                        }
                    }, 140);
                }
            }, true);

            function setNativeInputValue(input, value) {
                try {
                    var descriptor = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
                    if (descriptor && descriptor.set) {
                        descriptor.set.call(input, value);
                    } else {
                        input.value = value;
                    }
                    input.dispatchEvent(new Event('input', { bubbles: true }));
                    input.dispatchEvent(new Event('change', { bubbles: true }));
                } catch (e) {
                    input.value = value;
                }
            }

            window.__novaFillCredential = function(username, password) {
                var pwds = document.querySelectorAll('input[type="password"]');
                var pwdInput = pwds.length > 0 ? pwds[0] : null;
                var scope = (pwdInput && (pwdInput.form || pwdInput.closest('div, section, main'))) || document;
                var userCandidates = scope.querySelectorAll('input[type="email"], input[autocomplete="username"], input[autocomplete="email"], input[name*="user" i], input[name*="email" i], input[name*="login" i], input[type="text"]');
                var userInput = null;
                for (var i = 0; i < userCandidates.length; i++) {
                    var c = userCandidates[i];
                    if (c.type !== 'hidden' && !c.disabled && c.offsetParent !== null) {
                        userInput = c;
                        break;
                    }
                }
                var filled = false;
                if (userInput && username) {
                    setNativeInputValue(userInput, username);
                    filled = true;
                }
                if (pwdInput && password) {
                    setNativeInputValue(pwdInput, password);
                    filled = true;
                }
                return filled;
            };

            // Web Page Translator DOM Engine + Bounded Dynamic Mutation Hook
            window.__novaCollectTranslatableNodes = function(forceRefresh) {
                try {
                    if (!document.body) return '[]';
                    var skipTags = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, CODE: 1, PRE: 1, SVG: 1, TEXTAREA: 1, INPUT: 1, SELECT: 1, OPTION: 1 };
                    var needsRebuild = forceRefresh || !window.__novaTransEntries || window.__novaTransEntries.length === 0;
                    if (!needsRebuild && window.__novaTransEntries[0] && window.__novaTransEntries[0].node && !window.__novaTransEntries[0].node.isConnected) {
                        needsRebuild = true;
                    }
                    if (needsRebuild) {
                        var entries = [];
                        var visited = 0;
                        var maxVisited = 8000;
                        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null, false);
                        var node;
                        while ((node = walker.nextNode())) {
                            visited++;
                            if (visited > maxVisited) break;
                            var parent = node.parentElement;
                            if (!parent) continue;
                            if (skipTags[parent.tagName]) continue;
                            if (parent.closest && parent.closest('.notranslate, [contenteditable="true"], [aria-hidden="true"], #nova-yt-bottom-bar, svg, .material-icons, .material-symbols-outlined, .material-symbols-rounded, .fa, .fas, .far, .fab')) continue;
                            var raw = node.nodeValue || '';
                            var trimmed = raw.trim();
                            if (trimmed.length < 2 || trimmed.length > 800) continue;
                            if (!/[a-zA-Z\\u00C0-\\u024F\\u0400-\\u04FF\\u4E00-\\u9FFF\\u3040-\\u30FF\\uAC00-\\uD7AF]/.test(trimmed)) continue;
                            var leadingMatch = raw.match(/^\\s*/);
                            var trailingMatch = raw.match(/\\s*$/);
                            entries.push({
                                id: entries.length,
                                kind: 'text',
                                node: node,
                                original: raw,
                                trimmed: trimmed,
                                leading: leadingMatch ? leadingMatch[0] : '',
                                trailing: trailingMatch ? trailingMatch[0] : ''
                            });
                            if (entries.length >= 520) break;
                        }

                        var controls = document.querySelectorAll('input[type="submit"][value], input[type="button"][value], input[placeholder], textarea[placeholder]');
                        for (var k = 0; k < controls.length && entries.length < 600; k++) {
                            var ctrl = controls[k];
                            if (ctrl.closest && ctrl.closest('.notranslate, [aria-hidden="true"], #nova-yt-bottom-bar')) continue;
                            if ((ctrl.type === 'submit' || ctrl.type === 'button') && ctrl.value) {
                                var vTrim = ctrl.value.trim();
                                if (vTrim.length >= 2 && vTrim.length <= 200 && /[a-zA-Z\\u00C0-\\u024F]/.test(vTrim)) {
                                    entries.push({
                                        id: entries.length,
                                        kind: 'value',
                                        node: ctrl,
                                        original: ctrl.value,
                                        trimmed: vTrim,
                                        leading: '',
                                        trailing: ''
                                    });
                                }
                            }
                            if (ctrl.placeholder && entries.length < 600) {
                                var pTrim = ctrl.placeholder.trim();
                                if (pTrim.length >= 2 && pTrim.length <= 200 && /[a-zA-Z\\u00C0-\\u024F]/.test(pTrim)) {
                                    entries.push({
                                        id: entries.length,
                                        kind: 'placeholder',
                                        node: ctrl,
                                        original: ctrl.placeholder,
                                        trimmed: pTrim,
                                        leading: '',
                                        trailing: ''
                                    });
                                }
                            }
                        }
                        window.__novaTransEntries = entries;
                    }
                    var payload = [];
                    for (var i = 0; i < window.__novaTransEntries.length; i++) {
                        var item = window.__novaTransEntries[i];
                        payload.push({ id: item.id, text: item.trimmed });
                    }
                    return JSON.stringify(payload);
                } catch (e) {
                    return '[]';
                }
            };

            window.__novaApplyTranslations = function(translationsMap) {
                try {
                    if (!window.__novaTransEntries || !translationsMap) return 0;
                    window.__novaApplyingTranslation = true;
                    var applied = 0;
                    for (var i = 0; i < window.__novaTransEntries.length; i++) {
                        var entry = window.__novaTransEntries[i];
                        var translated = translationsMap[String(entry.id)] || translationsMap[entry.id];
                        if (typeof translated === 'string' && translated.length > 0 && entry.node) {
                            var nextVal = entry.leading + translated + entry.trailing;
                            if (entry.kind === 'value') {
                                entry.node.value = nextVal;
                            } else if (entry.kind === 'placeholder') {
                                entry.node.placeholder = nextVal;
                            } else {
                                entry.node.nodeValue = nextVal;
                            }
                            applied++;
                        }
                    }
                    window.__novaApplyingTranslation = false;
                    return applied;
                } catch (e) {
                    window.__novaApplyingTranslation = false;
                    return 0;
                }
            };

            window.__novaRestoreOriginalPage = function() {
                try {
                    window.__novaEnableDynamicTranslation(false);
                    if (!window.__novaTransEntries) return false;
                    window.__novaApplyingTranslation = true;
                    for (var i = 0; i < window.__novaTransEntries.length; i++) {
                        var entry = window.__novaTransEntries[i];
                        if (entry.node) {
                            if (entry.kind === 'value') {
                                entry.node.value = entry.original;
                            } else if (entry.kind === 'placeholder') {
                                entry.node.placeholder = entry.original;
                            } else {
                                entry.node.nodeValue = entry.original;
                            }
                        }
                    }
                    window.__novaApplyingTranslation = false;
                    return true;
                } catch (e) {
                    window.__novaApplyingTranslation = false;
                    return false;
                }
            };

            window.__novaEnableDynamicTranslation = function(enable) {
                try {
                    if (window.__novaTransObserver) {
                        window.__novaTransObserver.disconnect();
                        window.__novaTransObserver = null;
                    }
                    clearTimeout(window.__novaTransDebounce);
                    if (!enable || !(window.__novaFlags && window.__novaFlags.dynamicTranslator) || !document.body) return;
                    var passes = 0;
                    window.__novaTransObserver = new MutationObserver(function(mutations) {
                        if (!(window.__novaFlags && window.__novaFlags.dynamicTranslator)) {
                            window.__novaEnableDynamicTranslation(false);
                            return;
                        }
                        if (window.__novaApplyingTranslation || passes >= 6) return;
                        var addedNodes = false;
                        for (var i = 0; i < mutations.length; i++) {
                            if (mutations[i].addedNodes && mutations[i].addedNodes.length > 0) {
                                addedNodes = true;
                                break;
                            }
                        }
                        if (!addedNodes) return;
                        clearTimeout(window.__novaTransDebounce);
                        window.__novaTransDebounce = setTimeout(function() {
                            passes++;
                            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novaPageEvent) {
                                window.webkit.messageHandlers.novaPageEvent.postMessage({ type: 'dynamicTranslationNeeded' });
                            }
                        }, 1100);
                    });
                    window.__novaTransObserver.observe(document.body, { childList: true, subtree: true });
                } catch (e) {}
            };

            window.__novaShieldDarkInit = true;
            \(darkJS)

            sweepAdContainers(true);
            reportVideoState();
            setTimeout(function() {
                sweepAdContainers(true);
                reportVideoState();
            }, 900);
            document.addEventListener('loadedmetadata', reportVideoState, true);
            document.addEventListener('playing', reportVideoState, true);
            window.addEventListener('pagehide', function() {
                try {
                    if (window.__novaYTInterval) {
                        clearInterval(window.__novaYTInterval);
                        window.__novaYTInterval = null;
                    }
                    clearTimeout(window.__novaShortsScrollTimer);
                    clearTimeout(window.__novaTransDebounce);
                    if (window.__novaTransObserver) {
                        window.__novaTransObserver.disconnect();
                        window.__novaTransObserver = null;
                    }
                    if (typeof observedShortsObservers !== 'undefined' && Array.isArray(observedShortsObservers)) {
                        for (var i = 0; i < observedShortsObservers.length; i++) {
                            if (observedShortsObservers[i] && observedShortsObservers[i].obs) {
                                observedShortsObservers[i].obs.disconnect();
                            }
                        }
                        observedShortsObservers = [];
                    }
                } catch (e) {}
            }, { passive: true });
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    static func forceDarkModeToggleJS(enabled: Bool) -> String {
        let flag = enabled ? "true" : "false"
        return """
        (function() {
            if (window.top !== window.self) return;
            var enable = \(flag);
            var existing = document.getElementById('nova-force-dark-css');
            var root = document.documentElement;
            if (!root) return;
            var host = (location.hostname || '').toLowerCase();
            var isDesktopYT = host.indexOf('youtube.com') !== -1 && !!document.querySelector('ytd-app');

            if (!enable) {
                if (existing) existing.remove();
                root.removeAttribute('data-nova-dark');
                if (root.dataset.novaYtDark === '1') {
                    root.removeAttribute('dark');
                    root.style.colorScheme = '';
                    delete root.dataset.novaYtDark;
                }
                return;
            }

            if (isDesktopYT) {
                if (existing) existing.remove();
                root.removeAttribute('data-nova-dark');
                root.setAttribute('dark', 'true');
                root.style.colorScheme = 'dark';
                root.dataset.novaYtDark = '1';
                return;
            }

            if (!existing) {
                var style = document.createElement('style');
                style.id = 'nova-force-dark-css';
                style.textContent = [
                    'html[data-nova-dark="1"] { color-scheme: dark !important; background: #111318 !important; filter: invert(0.92) hue-rotate(180deg) !important; }',
                    'html[data-nova-dark="1"] img, html[data-nova-dark="1"] video, html[data-nova-dark="1"] picture, html[data-nova-dark="1"] canvas, html[data-nova-dark="1"] iframe, html[data-nova-dark="1"] .ytm-media-item-thumbnail-renderer, html[data-nova-dark="1"] [style*="background-image"] { filter: invert(1) hue-rotate(180deg) !important; }'
                ].join('\\n');
                (document.head || root).appendChild(style);
            }
            root.setAttribute('data-nova-dark', '1');
        })();
        """
    }
}
