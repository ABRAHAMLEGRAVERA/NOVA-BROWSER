import Combine
import Foundation
import SwiftUI
import WebKit

enum LibrarySection: String, CaseIterable, Identifiable {
    case bookmarks = "Favoritos"
    case history = "Historial"

    var id: String { rawValue }
}

@MainActor
final class BrowserViewModel: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID
    @Published var addressBarText: String = ""
    @Published var isEditingAddressBar: Bool = false
    @Published var focusAddressBarTrigger: Int = 0

    @Published var bookmarks: [BookmarkItem] = []
    @Published var history: [HistoryEntry] = []
    @Published var shortcuts: [QuickShortcut] = []
    @Published var settings: BrowserSettings

    @Published var showTabSwitcher: Bool = false
    @Published var showLibrary: Bool = false
    @Published var libraryInitialTab: LibrarySection = .bookmarks
    @Published var showSettings: Bool = false
    @Published var showPasswords: Bool = false
    @Published var showAdBlockPopover: Bool = false
    @Published var showShareSheet: Bool = false
    @Published var shareFileURL: URL? = nil
    @Published var showDownloads: Bool = false
    @Published var showShortcutEditor: Bool = false
    @Published var editingShortcut: QuickShortcut? = nil
    @Published var toastMessage: String? = nil
    /// Recently closed regular tabs (most recent last) so they can be reopened from the tab switcher.
    @Published private(set) var recentlyClosedTabs: [BrowserTab] = []
    private var pendingReloadAfterRuleUpdate: UUID?
    private var activeVideoWasPlayingBeforeResign = false

    let adBlocker: AdBlockerEngine
    let webViewPool: WebViewPool
    let downloadManager: DownloadManager
    let passwordStore: PasswordStore
    private let store: PersistenceStore
    private var cancellables = Set<AnyCancellable>()
    private var toastDismissWorkItem: DispatchWorkItem?
    private var settingsSaveWorkItem: DispatchWorkItem?
    private var powerActivityToken: NSObjectProtocol?

    init(store: PersistenceStore = PersistenceStore()) {
        self.store = store
        self.adBlocker = AdBlockerEngine()
        self.webViewPool = WebViewPool()
        self.downloadManager = DownloadManager()
        self.passwordStore = PasswordStore()

        let loadedSettings = store.loadSettings()
        self.settings = loadedSettings
        self.bookmarks = store.loadBookmarks()
        self.history = store.loadHistory()
        self.shortcuts = store.loadShortcuts()

        if loadedSettings.restoreTabsOnLaunch,
           let snapshot = store.loadTabsSnapshot(),
           !snapshot.tabs.isEmpty {
            self.tabs = snapshot.tabs
            self.activeTabID = snapshot.activeTabID ?? snapshot.tabs[0].id
        } else {
            let initialTab = BrowserTab(
                title: "Inicio",
                urlString: loadedSettings.homePageMode == .customURL ? loadedSettings.customHomeURLString : nil,
                isDesktopMode: loadedSettings.defaultDesktopMode
            )
            self.tabs = [initialTab]
            self.activeTabID = initialTab.id
        }

        syncAddressBarToActiveTab()
        observeAdBlocker()
        observeDownloads()
        adBlocker.prepareInitialRules(
            enabled: loadedSettings.adBlockerEnabled,
            whitelistedDomains: loadedSettings.whitelistedDomains
        )
        // Cookies live in WebKit's own persistent store. The old plaintext UserDefaults mirror is gone.
        PrivacyDataManager.purgeLegacyCookieBackup()
        downloadManager.webViewProvider = { [weak pool = webViewPool] in
            pool?.anyLiveWebView()
        }
        let liveIDs = Set(tabs.map { $0.id })
        webViewPool.pruneSavedStates(keeping: liveIDs)
        TabSnapshotStore.shared.prune(keeping: liveIDs)
    }

    var activeTab: BrowserTab {
        if let found = tabs.first(where: { $0.id == activeTabID }) {
            return found
        }
        return tabs[0]
    }

    var activeTabIndex: Int {
        tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
    }

    var normalTabsCount: Int {
        tabs.filter { !$0.isIncognito }.count
    }

    var incognitoTabsCount: Int {
        tabs.filter { $0.isIncognito }.count
    }

    var isCurrentPageBookmarked: Bool {
        guard let urlString = activeTab.urlString else { return false }
        return bookmarks.contains { $0.urlString == urlString }
    }

    var isCurrentSiteWhitelisted: Bool {
        adBlocker.isDomainWhitelisted(activeTab.currentHost, whitelistedDomains: settings.whitelistedDomains)
    }

    var matchingCredentialsForActiveTab: [PasswordCredential] {
        passwordStore.matchingCredentials(for: activeTab.currentHost)
    }

    var resolvedColorScheme: ColorScheme? {
        switch settings.appearanceMode {
        case .automatic: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private func observeAdBlocker() {
        adBlocker.$compiledRuleList
            .receive(on: RunLoop.main)
            .sink { [weak self] ruleList in
                guard let self = self else { return }
                self.webViewPool.updateContentRuleList(
                    ruleList,
                    enabled: self.settings.adBlockerEnabled,
                    tabs: self.tabs,
                    isWhitelistedHost: { host in
                        self.adBlocker.isDomainWhitelisted(host, whitelistedDomains: self.settings.whitelistedDomains)
                    }
                )
                if let tabID = self.pendingReloadAfterRuleUpdate {
                    self.pendingReloadAfterRuleUpdate = nil
                    self.webViewPool.runtime(for: tabID)?.webView.reloadFromOrigin()
                }
            }
            .store(in: &cancellables)
    }

    private func observeDownloads() {
        downloadManager.$items
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshSystemPowerActivity()
            }
            .store(in: &cancellables)
    }

    func refreshSystemPowerActivity() {
        let shouldKeepResponsive = activeTab.hasVideoOnPage || downloadManager.activeDownloadsCount > 0
        if shouldKeepResponsive {
            if powerActivityToken == nil {
                powerActivityToken = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated],
                    reason: "Active video playback or download in NOVA Browser"
                )
            }
        } else if let token = powerActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            powerActivityToken = nil
        }
    }

    /// App is about to lose focus (app switcher, another app, notification shade...). Nothing is destroyed here.
    func handleAppWillResignActive() {
        persistTabsSnapshot()
        flushPendingSettings()
        captureSnapshotOfActiveTab()
        // Remember which videos were playing so they can be re-attached on return (avoids the black frame).
        if let runtime = webViewPool.runtime(for: activeTabID), activeTab.hasVideoOnPage {
            activeVideoWasPlayingBeforeResign = true
            runtime.webView.evaluateJavaScript(
                "(function(){var a=[];document.querySelectorAll('video').forEach(function(v,i){if(!v.paused&&!v.ended){a.push(i);}});window.__novaWasPlaying=a;return a.length;})();",
                completionHandler: nil
            )
        } else {
            activeVideoWasPlayingBeforeResign = false
        }
    }

    func handleAppDidBecomeActive() {
        refreshSystemPowerActivity()
        guard let runtime = webViewPool.runtime(for: activeTabID) else { return }
        runtime.webView.setNeedsLayout()
        guard activeVideoWasPlayingBeforeResign || activeTab.hasVideoOnPage else { return }
        activeVideoWasPlayingBeforeResign = false
        // Re-attach the video layer: resume what was playing, or nudge a frozen/black frame by re-seeking.
        runtime.webView.evaluateJavaScript(
            "(function(){var a=window.__novaWasPlaying||[];var vs=document.querySelectorAll('video');for(var k=0;k<a.length;k++){var v=vs[a[k]];if(!v)continue;if(v.paused){var p=v.play();if(p&&p.catch){p.catch(function(){});}}else{try{v.currentTime=v.currentTime;}catch(e){}}}window.__novaWasPlaying=[];return true;})();",
            completionHandler: nil
        )
    }

    /// App entered the background: persist everything needed to restore, keep the selected tab alive.
    func handleAppDidEnterBackground() {
        persistTabsSnapshot()
        flushPendingSettings()
        webViewPool.persistInteractionStatesOfLiveTabs()

        // The selected tab (and the most recently used other tab) keep their WebViews so a quick app
        // switch never reloads anything. Older tabs are reclaimed with their back/forward state saved.
        webViewPool.trimMemoryForBackground(keepingActiveVideoTabID: activeTabID)
        refreshSystemPowerActivity()
    }

    // MARK: - WebView Runtime

    func ensureRuntime(for tab: BrowserTab) -> WebTabRuntime {
        let isWhitelisted = adBlocker.isDomainWhitelisted(tab.currentHost, whitelistedDomains: settings.whitelistedDomains)
        return webViewPool.getOrCreateRuntime(
            for: tab,
            adBlockerRuleList: adBlocker.compiledRuleList,
            adBlockerEnabled: settings.adBlockerEnabled,
            isWhitelisted: isWhitelisted,
            forceDarkWebPages: settings.forceDarkWebPages,
            videoPerformanceMode: settings.videoPerformanceMode
        ) { [weak self] tabID in
            guard let self = self else {
                fatalError("BrowserViewModel deallocated unexpectedly")
            }
            return WebViewCoordinator(tabID: tabID, viewModel: self, adBlockFilter: self.adBlocker.quickFilter)
        }
    }

    // MARK: - Navigation

    func submitAddressOrSearch(_ input: String) {
        isEditingAddressBar = false
        guard let url = URLResolver.resolveInput(input, searchEngine: settings.searchEngine) else {
            return
        }
        navigate(to: url, in: activeTabID)
    }

    func navigate(to url: URL, in targetTabID: UUID? = nil) {
        let tabID = targetTabID ?? activeTabID
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }

        tabs[idx].urlString = url.absoluteString
        tabs[idx].errorMessage = nil
        tabs[idx].failedURLString = nil
        tabs[idx].isLoading = true
        tabs[idx].estimatedProgress = 0.08
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        tabs[idx].lastAccessedAt = Date()
        if tabs[idx].title == "Inicio" {
            tabs[idx].title = URLResolver.displayTitle(for: url, pageTitle: nil)
        }

        if tabID == activeTabID && !isEditingAddressBar {
            addressBarText = url.absoluteString
        }

        if let runtime = webViewPool.runtime(for: tabID) {
            runtime.hasLoadedInitialURL = true
            runtime.webView.load(URLRequest(url: url))
        }
        persistTabsSnapshot()
    }

    func goBack() {
        // Uses the real WKWebView history only. When there is nothing to go back to we do nothing:
        // never close the tab, never throw away the page or its history.
        guard let runtime = webViewPool.runtime(for: activeTabID), runtime.webView.canGoBack else { return }
        runtime.webView.goBack()
    }

    func goForward() {
        guard let runtime = webViewPool.runtime(for: activeTabID) else { return }
        if runtime.webView.canGoForward {
            runtime.webView.goForward()
        }
    }

    func reloadOrStop() {
        guard !activeTab.isStartPage else { return }
        if let runtime = webViewPool.runtime(for: activeTabID) {
            if activeTab.isLoading {
                runtime.webView.stopLoading()
                tabs[activeTabIndex].isLoading = false
                tabs[activeTabIndex].estimatedProgress = 0
            } else if activeTab.errorMessage != nil,
                      let failed = activeTab.failedURLString,
                      let url = URL(string: failed) {
                navigate(to: url, in: activeTabID)
            } else {
                tabs[activeTabIndex].errorMessage = nil
                runtime.webView.reload()
            }
        } else if let url = activeTab.currentURL {
            navigate(to: url, in: activeTabID)
        }
    }

    func goHome() {
        isEditingAddressBar = false
        switch settings.homePageMode {
        case .novaStart:
            goToStartPageInActiveTab()
        case .customURL:
            if let url = URLResolver.resolveInput(settings.customHomeURLString, searchEngine: settings.searchEngine) {
                navigate(to: url, in: activeTabID)
            } else {
                goToStartPageInActiveTab()
            }
        }
    }

    private func goToStartPageInActiveTab() {
        let idx = activeTabIndex
        webViewPool.runtime(for: activeTabID)?.webView.stopLoading()
        webViewPool.removeRuntime(for: activeTabID, remainingIncognitoCount: incognitoTabsCount)
        tabs[idx].urlString = nil
        tabs[idx].title = "Inicio"
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].canGoBack = false
        tabs[idx].canGoForward = false
        tabs[idx].errorMessage = nil
        tabs[idx].failedURLString = nil
        tabs[idx].hasVideoOnPage = false
        tabs[idx].detectedVideoURLString = nil
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        addressBarText = ""
        refreshSystemPowerActivity()
        persistTabsSnapshot()
    }

    func isDesktopMode(tabID: UUID) -> Bool {
        tabs.first(where: { $0.id == tabID })?.isDesktopMode ?? false
    }

    func toggleDesktopMode() {
        let idx = activeTabIndex
        tabs[idx].isDesktopMode.toggle()
        let isDesktop = tabs[idx].isDesktopMode

        if let runtime = webViewPool.runtime(for: activeTabID) {
            runtime.webView.customUserAgent = isDesktop ? BrowserIdentity.desktopUserAgent : nil
            if !activeTab.isStartPage {
                runtime.webView.reload()
            }
        }
        showToast(isDesktop ? "Modo escritorio activado" : "Modo iPad predeterminado")
        persistTabsSnapshot()
    }

    func requestAddressBarFocus() {
        focusAddressBarTrigger += 1
    }

    func toggleForceDarkWebPages() {
        settings.forceDarkWebPages.toggle()
        store.saveSettings(settings)
        webViewPool.applyForceDarkMode(settings.forceDarkWebPages)
        showToast(settings.forceDarkWebPages ? "Modo oscuro web activado" : "Modo oscuro web desactivado")
    }

    func setForceDarkWebPages(_ enabled: Bool) {
        settings.forceDarkWebPages = enabled
        store.saveSettings(settings)
        webViewPool.applyForceDarkMode(enabled)
    }

    // MARK: - Video Fullscreen, Picture-in-Picture & Downloads

    func triggerNativeVideoFullscreen() {
        guard let runtime = webViewPool.runtime(for: activeTabID) else {
            showToast("Abre un vídeo primero")
            return
        }
        runtime.webView.evaluateJavaScript("window.__novaEnterVideoFullscreen ? window.__novaEnterVideoFullscreen() : false;") { [weak self] result, _ in
            Task { @MainActor in
                let ok = (result as? Bool) ?? false
                if !ok {
                    self?.showToast("No se detectó ningún vídeo reproducible en esta página")
                }
            }
        }
    }

    func triggerPictureInPicture() {
        guard let runtime = webViewPool.runtime(for: activeTabID) else {
            showToast("Abre un vídeo primero")
            return
        }
        runtime.webView.evaluateJavaScript("window.__novaEnterPictureInPicture ? window.__novaEnterPictureInPicture() : false;") { [weak self] result, _ in
            Task { @MainActor in
                let ok = (result as? Bool) ?? false
                if !ok {
                    self?.showToast("Reproduce primero el vídeo para abrir la ventana flotante")
                }
            }
        }
    }

    func downloadDetectedVideo() {
        guard let raw = activeTab.detectedVideoURLString, let url = URL(string: raw) else {
            showToast("Este vídeo usa streaming protegido o fragmentado")
            return
        }
        let suggested = "\(URLResolver.normalizeDomainString(activeTab.currentHost ?? "video"))-\(Int(Date().timeIntervalSince1970)).mp4"
        downloadManager.startDirectDownload(
            url: url,
            suggestedFilename: suggested,
            referer: activeTab.urlString,
            incognito: activeTab.isIncognito
        )
        showDownloads = true
        showToast("Descarga iniciada")
    }

    func handleStartedWKDownload(_ download: WKDownload, url: URL?, webView: WKWebView? = nil) {
        downloadManager.attachWKDownload(download, initialURL: url, webView: webView)
        showToast("Descargando archivo...")
    }

    func handleVideoDetection(tabID: UUID, hasVideo: Bool, directURLString: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].hasVideoOnPage = hasVideo
        tabs[idx].detectedVideoURLString = directURLString
        if hasVideo { AudioSessionController.activatePlayback() }
        if tabID == activeTabID {
            refreshSystemPowerActivity()
            if !hasVideo && downloadManager.activeDownloadsCount == 0 && !tabs.contains(where: { $0.hasVideoOnPage }) {
                AudioSessionController.deactivatePlayback()
            }
        }
    }

    // MARK: - Password Manager

    func handleCredentialPrompt(tabID: UUID, domain: String, username: String, password: String) {
        guard settings.autoSavePasswords else { return }
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }), !tabs[idx].isIncognito else { return }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDomain = URLResolver.normalizeDomainString(domain)
        guard !cleanUser.isEmpty, !password.isEmpty, !normalizedDomain.isEmpty else { return }

        let alreadyIdentical = passwordStore.credentials.contains {
            URLResolver.normalizeDomainString($0.domain) == normalizedDomain &&
            $0.username.caseInsensitiveCompare(cleanUser) == .orderedSame &&
            $0.password == password
        }
        if !alreadyIdentical {
            tabs[idx].pendingCredentialSave = PendingCredentialSave(
                domain: normalizedDomain,
                username: cleanUser,
                password: password
            )
        }
    }

    func savePendingCredential() {
        let idx = activeTabIndex
        guard let pending = tabs[idx].pendingCredentialSave else { return }
        passwordStore.saveCredential(domain: pending.domain, username: pending.username, password: pending.password)
        tabs[idx].pendingCredentialSave = nil
        showToast("Contraseña guardada para \(pending.domain)")
    }

    func dismissPendingCredential() {
        tabs[activeTabIndex].pendingCredentialSave = nil
    }

    func fillCredential(_ credential: PasswordCredential) {
        guard let runtime = webViewPool.runtime(for: activeTabID) else {
            showToast("Abre primero la página de inicio de sesión")
            return
        }
        guard let userJSON = encodeJSString(credential.username),
              let passJSON = encodeJSString(credential.password) else {
            return
        }
        let js = "window.__novaFillCredential ? window.__novaFillCredential(\(userJSON), \(passJSON)) : false;"
        runtime.webView.evaluateJavaScript(js) { [weak self] result, _ in
            Task { @MainActor in
                let ok = (result as? Bool) ?? false
                self?.showToast(ok ? "Datos autocompletados" : "No se encontró un formulario de acceso en esta página")
            }
        }
    }

    private func encodeJSString(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    // MARK: - Page Translator

    func translateActivePage(to language: TranslationLanguage? = nil) {
        let target = language ?? settings.defaultTranslationLanguage
        let tabID = activeTabID
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[idx].isStartPage,
              let runtime = webViewPool.runtime(for: tabID) else {
            showToast("Abre una página web para traducir")
            return
        }

        tabs[idx].isTranslating = true
        runtime.webView.evaluateJavaScript("window.__novaCollectTranslatableNodes ? window.__novaCollectTranslatableNodes(true) : '[]';") { [weak self] result, _ in
            Task { @MainActor in
                guard let self = self else { return }
                guard let jsonStr = result as? String,
                      let data = jsonStr.data(using: .utf8),
                      let nodes = try? JSONDecoder().decode([TranslationTextNode].self, from: data),
                      !nodes.isEmpty else {
                    if let currentIdx = self.tabs.firstIndex(where: { $0.id == tabID }) {
                        self.tabs[currentIdx].isTranslating = false
                    }
                    self.showToast("No se encontró texto traducible en esta página")
                    return
                }

                let translatedMap = await PageTranslatorService.translateNodes(nodes, targetLanguageCode: target.rawValue)
                guard !translatedMap.isEmpty else {
                    if let currentIdx = self.tabs.firstIndex(where: { $0.id == tabID }) {
                        self.tabs[currentIdx].isTranslating = false
                    }
                    self.showToast("No se pudo conectar con el traductor")
                    return
                }

                var stringKeyed: [String: String] = [:]
                for (id, val) in translatedMap {
                    stringKeyed[String(id)] = val
                }
                guard let payloadData = try? JSONSerialization.data(withJSONObject: stringKeyed),
                      let payloadJSON = String(data: payloadData, encoding: .utf8) else {
                    if let currentIdx = self.tabs.firstIndex(where: { $0.id == tabID }) {
                        self.tabs[currentIdx].isTranslating = false
                    }
                    return
                }

                self.webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript("window.__novaApplyTranslations ? window.__novaApplyTranslations(\(payloadJSON)) : 0;") { _, _ in
                    Task { @MainActor in
                        if let currentIdx = self.tabs.firstIndex(where: { $0.id == tabID }) {
                            self.tabs[currentIdx].isTranslating = false
                            self.tabs[currentIdx].isPageTranslated = true
                            self.tabs[currentIdx].translatedLanguageName = target.displayName
                        }
                        self.showToast("Página traducida a \(target.displayName)")
                    }
                }
            }
        }
    }

    func restoreOriginalPage() {
        let tabID = activeTabID
        webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript("window.__novaRestoreOriginalPage ? window.__novaRestoreOriginalPage() : false;", completionHandler: nil)
        if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[idx].isPageTranslated = false
            tabs[idx].translatedLanguageName = nil
            tabs[idx].isTranslating = false
        }
        showToast("Idioma original restaurado")
    }

    // MARK: - Tabs

    func createNewTab(url: URL? = nil, isIncognito: Bool = false, select: Bool = true, openerTabID: UUID? = nil) {
        let initialURL: String?
        if let url = url {
            initialURL = url.absoluteString
        } else if settings.homePageMode == .customURL && !isIncognito {
            initialURL = URLResolver.resolveInput(settings.customHomeURLString, searchEngine: settings.searchEngine)?.absoluteString
        } else {
            initialURL = nil
        }

        let resolvedURL = initialURL.flatMap { URL(string: $0) }
        var newTab = BrowserTab(
            title: initialURL == nil ? (isIncognito ? "Incógnito" : "Inicio") : URLResolver.displayTitle(for: resolvedURL, pageTitle: nil),
            urlString: initialURL,
            isIncognito: isIncognito,
            isDesktopMode: settings.defaultDesktopMode
        )
        newTab.openerTabID = openerTabID
        if select { captureSnapshotOfActiveTab() }
        tabs.append(newTab)
        if select {
            activeTabID = newTab.id
            isEditingAddressBar = false
            syncAddressBarToActiveTab()
        }
        persistTabsSnapshot()
    }

    func openLinkInNewTab(url: URL, inheritIncognitoFrom sourceTabID: UUID) {
        let isIncognito = tabs.first(where: { $0.id == sourceTabID })?.isIncognito ?? false
        createNewTab(url: url, isIncognito: isIncognito, select: true, openerTabID: sourceTabID)
    }

    /// Creates the tab for a `window.open` popup. The WKWebView is built from the configuration WebKit passes in,
    /// which is what keeps `window.opener` / `postMessage` alive for OAuth and Google Identity flows.
    func openPopupTab(configuration: WKWebViewConfiguration, openerTabID: UUID, targetURL: URL?) -> WKWebView? {
        guard let opener = tabs.first(where: { $0.id == openerTabID }) else { return nil }
        var popup = BrowserTab(
            title: "Cargando…",
            urlString: targetURL?.absoluteString ?? "about:blank",
            isIncognito: opener.isIncognito,
            isDesktopMode: opener.isDesktopMode
        )
        popup.openerTabID = openerTabID
        popup.isPopupWindow = true

        let coordinator = WebViewCoordinator(tabID: popup.id, viewModel: self, adBlockFilter: adBlocker.quickFilter)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        if opener.isDesktopMode { webView.customUserAgent = BrowserIdentity.desktopUserAgent }
        webViewPool.adoptPopupRuntime(
            tabID: popup.id,
            isIncognito: opener.isIncognito,
            webView: webView,
            coordinator: coordinator
        )

        captureSnapshotOfActiveTab()
        tabs.append(popup)
        activeTabID = popup.id
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        return webView
    }

    func selectTab(_ tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if tabID != activeTabID { captureSnapshotOfActiveTab() }
        tabs[idx].lastAccessedAt = Date()
        activeTabID = tabID
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        refreshSystemPowerActivity()
        persistTabsSnapshot()
    }

    func closeTab(_ tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let closed = tabs[idx]
        let wasActive = (tabID == activeTabID)
        rememberClosedTab(closed)
        tabs.remove(at: idx)

        let remainingIncognito = tabs.filter { $0.isIncognito }.count
        webViewPool.removeRuntime(for: tabID, remainingIncognitoCount: remainingIncognito)
        TabSnapshotStore.shared.remove(tabID: tabID)

        if tabs.isEmpty {
            let replacement = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
            tabs = [replacement]
            activeTabID = replacement.id
        } else if wasActive {
            if let opener = closed.openerTabID, tabs.contains(where: { $0.id == opener }) {
                // Closing a tab that was opened from another one returns to it (popups, OAuth, downloads).
                activeTabID = opener
            } else {
                let nextIndex = min(idx, tabs.count - 1)
                activeTabID = tabs[nextIndex].id
            }
        }

        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        refreshSystemPowerActivity()
        persistTabsSnapshot()
    }

    private func rememberClosedTab(_ tab: BrowserTab) {
        guard !tab.isIncognito, !tab.isPopupWindow, !tab.isStartPage, tab.hasCommittedPage else { return }
        recentlyClosedTabs.append(tab)
        if recentlyClosedTabs.count > 10 {
            recentlyClosedTabs.removeFirst(recentlyClosedTabs.count - 10)
        }
    }

    func reopenLastClosedTab() {
        guard let last = recentlyClosedTabs.popLast(), let url = last.currentURL else { return }
        createNewTab(url: url, isIncognito: false, select: true)
        showToast("Pestaña reabierta")
    }

    /// A link/popup tab whose first navigation turned into a file download (Google Drive does this) would
    /// otherwise stay open and blank. Close it and go back to where the user was.
    func closeTabIfItOnlyExistedForDownload(tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              tab.openerTabID != nil,
              !tab.hasCommittedPage else { return }
        closeTab(tabID)
    }

    func setBlankPageSuspected(tabID: UUID, suspected: Bool) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        guard tabs[idx].blankPageSuspected != suspected else { return }
        tabs[idx].blankPageSuspected = suspected
    }

    func dismissBlankPageBanner() {
        setBlankPageSuspected(tabID: activeTabID, suspected: false)
    }

    func retryBlankPage(withoutBlocker: Bool) {
        let tabID = activeTabID
        setBlankPageSuspected(tabID: tabID, suspected: false)
        if withoutBlocker, let host = activeTab.currentHost {
            addWhitelistDomain(URLResolver.normalizeDomainString(host))
            pendingReloadAfterRuleUpdate = tabID
            // Fallback in case the rule list publishes nothing new.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, self.pendingReloadAfterRuleUpdate == tabID else { return }
                self.pendingReloadAfterRuleUpdate = nil
                self.webViewPool.runtime(for: tabID)?.webView.reloadFromOrigin()
            }
            showToast("Bloqueador pausado en este sitio")
        } else {
            webViewPool.runtime(for: tabID)?.webView.reloadFromOrigin()
        }
    }

    func handleWebContentProcessTerminated(tabID: UUID) {
        guard let runtime = webViewPool.runtime(for: tabID),
              let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        runtime.crashRecoveryCount += 1
        tabs[idx].isLoading = false
        if runtime.crashRecoveryCount > 2 {
            tabs[idx].errorMessage = "La página se cerró varias veces seguidas por falta de memoria. Cierra otras pestañas e inténtalo de nuevo."
            tabs[idx].failedURLString = tabs[idx].urlString
            return
        }
        if runtime.webView.url != nil {
            runtime.webView.reload()
        } else if let url = tabs[idx].currentURL {
            runtime.webView.load(URLRequest(url: url))
        }
    }

    func offerSystemBrowserSignIn(for url: URL?) {
        guard let url = url, let presenter = Self.topViewController() else { return }
        let host = url.host ?? "El sitio"
        let alert = UIAlertController(
            title: "Inicio de sesión no permitido aquí",
            message: "\(host) no permite iniciar sesión dentro de navegadores integrados. Puedes completarlo en Safari; la sesión iniciada allí no se comparte con NOVA.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel))
        alert.addAction(UIAlertAction(title: "Abrir en Safari", style: .default) { _ in
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        })
        presenter.present(alert, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var current = scenes.first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        while let presented = current?.presentedViewController { current = presented }
        return current
    }

    // MARK: - Page diagnostics

    /// Copies a short technical report about the current page to the clipboard (UA, viewport, layout widths,
    /// content mode, blocker state). Used to verify layout/blank-page issues on the real device.
    func copyPageDiagnostics() {
        guard let runtime = webViewPool.runtime(for: activeTabID) else {
            showToast("Abre una página primero")
            return
        }
        let webView = runtime.webView
        let tab = activeTab
        let js = """
        (function() {
            var de = document.documentElement || {};
            var vv = window.visualViewport || {};
            var meta = document.querySelector('meta[name=viewport]');
            return JSON.stringify({
                ua: navigator.userAgent,
                innerWidth: window.innerWidth, innerHeight: window.innerHeight,
                clientWidth: de.clientWidth, scrollWidth: de.scrollWidth,
                devicePixelRatio: window.devicePixelRatio,
                visualViewportScale: vv.scale, visualViewportOffsetLeft: vv.offsetLeft,
                scrollX: window.scrollX,
                viewportMeta: meta ? meta.content : null,
                bodyChildren: document.body ? document.body.children.length : -1,
                readyState: document.readyState
            });
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, error in
            Task { @MainActor in
                guard let self = self else { return }
                let page = (result as? String) ?? "js-error: \(error?.localizedDescription ?? "unknown")"
                let report = """
                NOVA diagnóstico
                url: \(tab.urlString ?? "-")
                iPadOS: \(BrowserIdentity.osVersion)
                modo escritorio: \(tab.isDesktopMode)
                content mode: \(webView.configuration.defaultWebpagePreferences.preferredContentMode.rawValue)
                bloqueador: \(self.settings.adBlockerEnabled ? "activo" : "desactivado"), exento: \(self.isCurrentSiteWhitelisted)
                frame webview: \(NSCoder.string(for: webView.frame))
                scroll contentSize: \(NSCoder.string(for: CGRect(origin: .zero, size: webView.scrollView.contentSize)))
                scroll contentOffset: \(webView.scrollView.contentOffset)
                pagina: \(page)
                """
                UIPasteboard.general.string = report
                self.showToast("Diagnóstico copiado al portapapeles")
            }
        }
    }

    // MARK: - Tab thumbnails

    func captureSnapshotOfActiveTab(completion: (() -> Void)? = nil) {
        guard !activeTab.isStartPage,
              let runtime = webViewPool.runtime(for: activeTabID) else {
            completion?()
            return
        }
        TabSnapshotStore.shared.capture(
            webView: runtime.webView,
            tabID: activeTabID,
            isIncognito: activeTab.isIncognito,
            completion: completion
        )
    }

    /// Opens the Chrome-style tab grid, with a fresh thumbnail of the page the user is leaving.
    func openTabSwitcher() {
        var shown = false
        let show: () -> Void = { [weak self] in
            guard !shown else { return }
            shown = true
            self?.showTabSwitcher = true
        }
        captureSnapshotOfActiveTab(completion: show)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: show)
    }

    func moveTab(_ tabID: UUID, before targetID: UUID) {
        guard tabID != targetID,
              let from = tabs.firstIndex(where: { $0.id == tabID }),
              let to = tabs.firstIndex(where: { $0.id == targetID }) else { return }
        let tab = tabs.remove(at: from)
        // The dragged tab takes the position of the tab it is dropped on.
        tabs.insert(tab, at: min(to, tabs.count))
        persistTabsSnapshot()
    }

    func closeAllIncognitoTabs() {
        let incognitoIDs = tabs.filter { $0.isIncognito }.map { $0.id }
        for id in incognitoIDs {
            webViewPool.removeRuntime(for: id, remainingIncognitoCount: 0)
        }
        tabs.removeAll { $0.isIncognito }
        if tabs.isEmpty {
            let replacement = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
            tabs = [replacement]
            activeTabID = replacement.id
        } else if !tabs.contains(where: { $0.id == activeTabID }) {
            activeTabID = tabs[0].id
        }
        syncAddressBarToActiveTab()
        persistTabsSnapshot()
        showToast("Pestañas privadas cerradas")
    }

    func closeAllTabs() {
        webViewPool.removeAllRuntimes()
        TabSnapshotStore.shared.removeAll()
        let fresh = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
        tabs = [fresh]
        activeTabID = fresh.id
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        persistTabsSnapshot()
    }

    func syncAddressBarToActiveTab() {
        addressBarText = activeTab.urlString ?? ""
    }

    // MARK: - Coordinator Callbacks

    func shouldBlockNavigation(url: URL, currentHost: String?, isMainFrame: Bool) -> Bool {
        if isMainFrame && currentHost == nil {
            return false
        }
        return adBlocker.shouldBlockNavigationURL(
            url,
            currentHost: currentHost,
            whitelistedDomains: settings.whitelistedDomains,
            enabled: settings.adBlockerEnabled
        )
    }

    func shouldBlockPopup(url: URL?, sourceHost: String?) -> Bool {
        adBlocker.shouldBlockPopupURL(
            url,
            sourceHost: sourceHost,
            whitelistedDomains: settings.whitelistedDomains,
            enabled: settings.adBlockerEnabled
        )
    }

    func recordBlockedItems(tabID: UUID, count: Int) {
        guard count > 0 else { return }
        if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[idx].blockedCount += count
        }
        settings.totalBlockedLifetime += count
        scheduleDebouncedSettingsSave()
    }

    private func scheduleDebouncedSettingsSave() {
        settingsSaveWorkItem?.cancel()
        let snapshot = settings
        let work = DispatchWorkItem { [weak self] in
            self?.store.saveSettings(snapshot)
        }
        settingsSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func flushPendingSettings() {
        settingsSaveWorkItem?.cancel()
        settingsSaveWorkItem = nil
        store.saveSettings(settings)
    }

    func handleWebViewTitleChange(tabID: UUID?, title: String?) {
        guard let tabID = tabID, let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if let clean = title?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty {
            tabs[idx].title = clean
        }
    }

    func handleWebViewURLChange(tabID: UUID?, url: URL?) {
        guard let tabID = tabID, let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        guard let url = url else { return }
        let abs = url.absoluteString
        if abs != "about:blank" {
            tabs[idx].urlString = abs
            if tabID == activeTabID && !isEditingAddressBar {
                addressBarText = abs
            }
        }
    }

    func handleWebViewProgress(tabID: UUID?, progress: Double) {
        guard let tabID = tabID, let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].estimatedProgress = progress
    }

    func handleWebViewLoading(tabID: UUID?, isLoading: Bool) {
        guard let tabID = tabID, let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isLoading = isLoading
        if !isLoading {
            tabs[idx].estimatedProgress = 0
        }
    }

    func handleWebViewHistoryFlags(tabID: UUID?, canGoBack: Bool, canGoForward: Bool) {
        guard let tabID = tabID, let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].canGoBack = canGoBack
        tabs[idx].canGoForward = canGoForward
    }

    func handleDidStartNavigation(tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].errorMessage = nil
        tabs[idx].failedURLString = nil
        tabs[idx].hasVideoOnPage = false
        tabs[idx].detectedVideoURLString = nil
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        tabs[idx].blankPageSuspected = false
        tabs[idx].isLoading = true
        if tabID == activeTabID {
            refreshSystemPowerActivity()
        }
    }

    func handleDidFinishNavigation(tabID: UUID, url: URL?, title: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].errorMessage = nil

        if let url = url, url.absoluteString != "about:blank" {
            tabs[idx].urlString = url.absoluteString
            tabs[idx].title = URLResolver.displayTitle(for: url, pageTitle: title)
            if tabID == activeTabID && !isEditingAddressBar {
                addressBarText = url.absoluteString
            }
            if !tabs[idx].isIncognito {
                recordHistory(title: tabs[idx].title, urlString: url.absoluteString)
            }
        }

        // Content rule lists (including per-site exceptions) are kept in sync by observeAdBlocker();
        // re-binding them after every page load was redundant work on a 2 GB device.
        tabs[idx].hasCommittedPage = true
        webViewPool.runtime(for: tabID)?.crashRecoveryCount = 0

        persistTabsSnapshot()
    }

    func handleDidFailNavigation(tabID: UUID, message: String, failedURLString: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].errorMessage = message
        tabs[idx].failedURLString = failedURLString ?? tabs[idx].urlString
    }

    // MARK: - Bookmarks

    func toggleBookmarkForActiveTab() {
        guard let urlString = activeTab.urlString, !urlString.isEmpty else { return }
        if let existingIdx = bookmarks.firstIndex(where: { $0.urlString == urlString }) {
            bookmarks.remove(at: existingIdx)
            store.saveBookmarks(bookmarks)
            showToast("Eliminado de favoritos")
        } else {
            let item = BookmarkItem(title: activeTab.title, urlString: urlString)
            bookmarks.insert(item, at: 0)
            store.saveBookmarks(bookmarks)
            showToast("Guardado en favoritos")
        }
    }

    func addBookmark(title: String, urlString: String) {
        guard let url = URLResolver.resolveInput(urlString, searchEngine: settings.searchEngine) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = BookmarkItem(
            title: cleanTitle.isEmpty ? URLResolver.displayTitle(for: url, pageTitle: nil) : cleanTitle,
            urlString: url.absoluteString
        )
        bookmarks.insert(item, at: 0)
        store.saveBookmarks(bookmarks)
    }

    func updateBookmark(_ bookmark: BookmarkItem, title: String, urlString: String) {
        guard let idx = bookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
        if let resolved = URLResolver.resolveInput(urlString, searchEngine: settings.searchEngine) {
            bookmarks[idx].urlString = resolved.absoluteString
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            bookmarks[idx].title = cleanTitle
        }
        store.saveBookmarks(bookmarks)
    }

    func deleteBookmark(_ bookmark: BookmarkItem) {
        bookmarks.removeAll { $0.id == bookmark.id }
        store.saveBookmarks(bookmarks)
    }

    // MARK: - History

    private func recordHistory(title: String, urlString: String) {
        if let first = history.first, first.urlString == urlString {
            history[0].title = title
            history[0].visitedAt = Date()
        } else {
            history.insert(HistoryEntry(title: title, urlString: urlString), at: 0)
            if history.count > 500 {
                history.removeLast(history.count - 500)
            }
        }
        store.saveHistory(history)
    }

    func deleteHistoryEntry(_ entry: HistoryEntry) {
        history.removeAll { $0.id == entry.id }
        store.saveHistory(history)
    }

    func clearHistory() {
        history.removeAll()
        store.saveHistory(history)
        showToast("Historial borrado")
    }

    // MARK: - Privacy & Cookies

    /// Kept for call-site compatibility. WebKit persists its own cookie store; NOVA no longer keeps a second,
    /// unprotected copy of session cookies.
    func flushCookiesToDisk(force: Bool = false) {}

    func clearCookies() {
        PrivacyDataManager.clearCookies { [weak self] in
            self?.showToast("Cookies eliminadas")
        }
    }

    func clearAllBrowsingData() {
        clearHistory()
        TabSnapshotStore.shared.removeAll()
        webViewPool.discardAllSavedStates()
        PrivacyDataManager.clearAllBrowsingData { [weak self] in
            self?.showToast("Cookies, caché e historial borrados")
        }
    }

    // MARK: - Shortcuts

    func saveShortcut(id: UUID?, title: String, urlString: String, colorHex: String) {
        guard let resolved = URLResolver.resolveInput(urlString, searchEngine: settings.searchEngine) else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? (resolved.host ?? "Sitio") : cleanTitle

        if let id = id, let idx = shortcuts.firstIndex(where: { $0.id == id }) {
            shortcuts[idx].title = finalTitle
            shortcuts[idx].urlString = resolved.absoluteString
            shortcuts[idx].colorHex = colorHex
        } else {
            shortcuts.append(QuickShortcut(title: finalTitle, urlString: resolved.absoluteString, colorHex: colorHex))
        }
        store.saveShortcuts(shortcuts)
    }

    func deleteShortcut(_ shortcut: QuickShortcut) {
        shortcuts.removeAll { $0.id == shortcut.id }
        store.saveShortcuts(shortcuts)
    }

    // MARK: - AdBlocker & Settings

    func setAdBlockerEnabled(_ enabled: Bool) {
        settings.adBlockerEnabled = enabled
        store.saveSettings(settings)
        adBlocker.setEnabled(enabled, whitelistedDomains: settings.whitelistedDomains)
        webViewPool.updateContentRuleList(
            adBlocker.compiledRuleList,
            enabled: enabled,
            tabs: tabs,
            isWhitelistedHost: { host in
                self.adBlocker.isDomainWhitelisted(host, whitelistedDomains: self.settings.whitelistedDomains)
            }
        )
        if !activeTab.isStartPage {
            webViewPool.runtime(for: activeTabID)?.webView.reload()
        }
    }

    func toggleWhitelistForActiveSite() {
        guard let host = activeTab.currentHost else { return }
        let normalized = URLResolver.normalizeDomainString(host)
        if isCurrentSiteWhitelisted {
            removeWhitelistDomain(normalized)
            showToast("Protección activada en \(normalized)")
        } else {
            addWhitelistDomain(normalized)
            showToast("Bloqueador pausado en \(normalized)")
        }
        if !activeTab.isStartPage {
            // Recompiling the rule list is asynchronous: reloading now would still use the old rules.
            let tabID = activeTabID
            pendingReloadAfterRuleUpdate = tabID
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self, self.pendingReloadAfterRuleUpdate == tabID else { return }
                self.pendingReloadAfterRuleUpdate = nil
                self.webViewPool.runtime(for: tabID)?.webView.reload()
            }
        }
    }

    func addWhitelistDomain(_ rawDomain: String) {
        let normalized = URLResolver.normalizeDomainString(rawDomain)
        guard !normalized.isEmpty, FilterListParser.isValidASCIIHostname(normalized) else { return }
        if !settings.whitelistedDomains.contains(normalized) {
            settings.whitelistedDomains.append(normalized)
            settings.whitelistedDomains.sort()
            store.saveSettings(settings)
            adBlocker.updateWhitelist(settings.whitelistedDomains, enabled: settings.adBlockerEnabled)
        }
    }

    func removeWhitelistDomain(_ domain: String) {
        let normalized = URLResolver.normalizeDomainString(domain)
        settings.whitelistedDomains.removeAll {
            URLResolver.normalizeDomainString($0) == normalized
        }
        store.saveSettings(settings)
        adBlocker.updateWhitelist(settings.whitelistedDomains, enabled: settings.adBlockerEnabled)
    }

    func refreshAdBlockerList() {
        adBlocker.refreshRemoteFilterList(
            whitelistedDomains: settings.whitelistedDomains,
            enabled: settings.adBlockerEnabled
        )
    }

    func updateSettings(_ mutate: (inout BrowserSettings) -> Void) {
        mutate(&settings)
        store.saveSettings(settings)
    }

    // MARK: - Persistence & Toast

    func persistTabsSnapshot() {
        let persistable = tabs.filter { !$0.isPopupWindow }
        let safeActive = persistable.contains(where: { $0.id == activeTabID })
            ? activeTabID
            : (activeTab.openerTabID.flatMap { id in persistable.first(where: { $0.id == id })?.id } ?? persistable.first?.id ?? activeTabID)
        store.saveTabsSnapshot(PersistedTabsSnapshot(tabs: persistable, activeTabID: safeActive))
    }

    func showToast(_ message: String) {
        toastDismissWorkItem?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            toastMessage = message
        }
        let workItem = DispatchWorkItem { [weak self] in
            withAnimation(.easeInOut(duration: 0.2)) {
                self?.toastMessage = nil
            }
        }
        toastDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: workItem)
    }
}
