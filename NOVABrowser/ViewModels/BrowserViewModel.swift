import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

enum LibrarySection: String, CaseIterable, Identifiable {
    case bookmarks = "Favoritos"
    case history = "Historial"

    var id: String { rawValue }
}

@MainActor
final class WebPopupSession: Identifiable, ObservableObject {
    let id = UUID()
    let webView: WKWebView
    let parentTabID: UUID
    @Published var title: String
    @Published var urlString: String
    @Published var isLoading: Bool = true
    var delegateProxy: PopupWebViewDelegate?

    init(webView: WKWebView, parentTabID: UUID, initialURL: URL?) {
        self.webView = webView
        self.parentTabID = parentTabID
        self.title = initialURL?.host ?? "Iniciar sesión"
        self.urlString = initialURL?.absoluteString ?? ""
    }
}

@MainActor
final class BrowserViewModel: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var recentlyClosedTabs: [BrowserTab] = []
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
    @Published var showSiteInfoPopover: Bool = false
    @Published var showShareSheet: Bool = false
    @Published var shareFileURL: URL? = nil
    @Published var showDownloads: Bool = false
    @Published var showShortcutEditor: Bool = false
    @Published var editingShortcut: QuickShortcut? = nil
    @Published var activePopupSession: WebPopupSession? = nil
    @Published var pendingSystemBrowserSignInURL: URL? = nil
    @Published var pendingTranslationLanguage: TranslationLanguage? = nil
    @Published var toastMessage: String? = nil

    let adBlocker: AdBlockerEngine
    let webViewPool: WebViewPool
    let downloadManager: DownloadManager
    let passwordStore: PasswordStore
    private let store: PersistenceStore
    private var cancellables = Set<AnyCancellable>()
    private var toastDismissWorkItem: DispatchWorkItem?
    private var settingsSaveWorkItem: DispatchWorkItem?
    private var powerActivityToken: NSObjectProtocol?
    private var pendingReloadTabID: UUID?
    private var pendingPopupDismissSignInURL: URL? = nil
    private var activeTabTranslationTarget: [UUID: TranslationLanguage] = [:]

    init(
        store: PersistenceStore = PersistenceStore(),
        prepareAdBlocker: Bool = true
    ) {
        self.store = store
        self.adBlocker = AdBlockerEngine()
        self.webViewPool = WebViewPool()
        self.downloadManager = DownloadManager()
        self.passwordStore = PasswordStore()

        PrivacyDataManager.purgeLegacyCookieBackup()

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

        self.downloadManager.webViewProvider = { [weak self] in
            self?.webViewPool.anyLiveWebView()
        }
        self.downloadManager.cleanupOrphanParts()

        let validIDs = Set(self.tabs.map(\.id))
        self.webViewPool.pruneSavedStates(keeping: validIDs)
        TabSnapshotStore.shared.prune(keeping: validIDs)

        syncAddressBarToActiveTab()
        observeAdBlocker()
        observeDownloads()

        if prepareAdBlocker {
            adBlocker.prepareInitialRules(
                enabled: loadedSettings.adBlockerEnabled,
                upgradeHTTPToHTTPS: loadedSettings.upgradeHTTPToHTTPS,
                whitelistedDomains: loadedSettings.whitelistedDomains
            )
        }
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

    func preferredTranslationLanguage(for tab: BrowserTab) -> TranslationLanguage {
        if let host = tab.currentHost,
           let saved = settings.siteTranslationLanguages[URLResolver.normalizeDomainString(host)] {
            return saved
        }
        return settings.defaultTranslationLanguage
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
                if let targetTabID = self.pendingReloadTabID {
                    self.pendingReloadTabID = nil
                    if let tab = self.tabs.first(where: { $0.id == targetTabID }), !tab.isStartPage {
                        self.webViewPool.runtime(for: targetTabID)?.webView.reload()
                    }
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

    func handleAppWillResignActive() {
        persistTabsSnapshot()
        flushPendingSettings()
        if activeTab.hasVideoOnPage {
            webViewPool.runtime(for: activeTabID)?.webView.evaluateJavaScript(
                "window.__novaCapturePlayingVideos ? window.__novaCapturePlayingVideos() : false;",
                completionHandler: nil
            )
        }
        if !activeTab.isStartPage {
            webViewPool.captureThumbnail(for: activeTabID, isIncognito: activeTab.isIncognito)
        }
        webViewPool.persistInteractionStatesOfLiveTabs(tabs)
    }

    func handleAppDidEnterBackground() {
        persistTabsSnapshot()
        flushPendingSettings()
        webViewPool.persistInteractionStatesOfLiveTabs(tabs)
        downloadManager.prepareForBackgroundExecution()

        let sortedOthers = tabs
            .filter { $0.id != activeTabID && !$0.isStartPage }
            .sorted { $0.lastAccessedAt > $1.lastAccessedAt }
        let mruID = sortedOthers.first?.id
        webViewPool.trimMemoryForBackground(keepingActiveTabID: activeTabID, mruTabID: mruID)
        refreshSystemPowerActivity()
    }

    func handleAppDidBecomeActive() {
        downloadManager.endBackgroundTaskIfNeeded()
        refreshSystemPowerActivity()
        if activeTab.hasVideoOnPage {
            AudioSessionController.activatePlayback()
            webViewPool.runtime(for: activeTabID)?.webView.evaluateJavaScript(
                "window.__novaRecoverActiveVideo ? window.__novaRecoverActiveVideo() : false;",
                completionHandler: nil
            )
        } else {
            AudioSessionController.deactivatePlayback()
        }
    }

    // MARK: - OAuth / External Window Popups (Google Sign-In, etc.)

    func presentPopupSession(
        webView: WKWebView,
        delegate: PopupWebViewDelegate,
        initialURL: URL?,
        parentTabID: UUID
    ) {
        closePopupSession()
        let session = WebPopupSession(webView: webView, parentTabID: parentTabID, initialURL: initialURL)
        session.delegateProxy = delegate
        delegate.attachSession(session)
        activePopupSession = session
    }

    func closePopupSession() {
        if let session = activePopupSession {
            session.webView.stopLoading()
            session.webView.navigationDelegate = nil
            session.webView.uiDelegate = nil
            session.delegateProxy = nil
            activePopupSession = nil
        }
    }

    func queueSystemBrowserSignInAfterPopupDismiss(for url: URL?) {
        pendingPopupDismissSignInURL = url
    }

    func handlePopupSheetDismissed() {
        closePopupSession()
        if let deferredURL = pendingPopupDismissSignInURL {
            pendingPopupDismissSignInURL = nil
            pendingSystemBrowserSignInURL = deferredURL
        }
    }

    var systemBrowserSignInAlertMessage: String {
        if let token = BrowserIdentity.signInRejectionReasonToken(in: pendingSystemBrowserSignInURL) {
            return "Este proveedor bloquea el inicio de sesión dentro de navegadores integrados (\(token)). Puedes continuar de forma segura en Safari."
        }
        return "Este proveedor restringe el acceso integrado por políticas de seguridad del proveedor. Puedes continuar de forma segura en Safari."
    }

    func offerSystemBrowserSignIn(for url: URL?, tabID: UUID?) {
        guard let url = url ?? (tabID.flatMap { id in tabs.first(where: { $0.id == id })?.currentURL }) else {
            return
        }
        pendingSystemBrowserSignInURL = url
    }

    func openPendingSignInInSafari() {
        guard let url = pendingSystemBrowserSignInURL else { return }
        pendingSystemBrowserSignInURL = nil
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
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
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].blankPageSuspected = false
        tabs[idx].isLoading = true
        tabs[idx].estimatedProgress = 0.08
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        tabs[idx].lastAccessedAt = Date()
        if tabs[idx].title == "Inicio" || tabs[idx].title == "Incógnito" {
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
        tabs[activeTabIndex].httpFallbackCandidateURLString = nil
        guard let runtime = webViewPool.runtime(for: activeTabID),
              runtime.webView.canGoBack else {
            return
        }
        runtime.webView.goBack()
    }

    func goForward() {
        tabs[activeTabIndex].httpFallbackCandidateURLString = nil
        guard let runtime = webViewPool.runtime(for: activeTabID),
              runtime.webView.canGoForward else {
            return
        }
        runtime.webView.goForward()
    }

    func reloadOrStop() {
        guard !activeTab.isStartPage else { return }
        tabs[activeTabIndex].httpFallbackCandidateURLString = nil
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
                tabs[activeTabIndex].blankPageSuspected = false
                runtime.webView.reload()
            }
        } else if let url = activeTab.currentURL {
            navigate(to: url, in: activeTabID)
        }
    }

    func reloadCurrentTabFallback(tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }),
              let url = tab.currentURL else {
            return
        }
        navigate(to: url, in: tabID)
    }

    func handleHTTPSUpgradeUnavailable(tabID: UUID, unencryptedURLString: String) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].blankPageSuspected = false
        tabs[idx].errorMessage = nil
        tabs[idx].failedURLString = nil
        tabs[idx].httpFallbackCandidateURLString = unencryptedURLString
    }

    func proceedWithoutHTTPSEncryption() {
        let idx = activeTabIndex
        guard let candidate = tabs[idx].httpFallbackCandidateURLString,
              let url = URL(string: candidate) else {
            return
        }
        tabs[idx].httpFallbackCandidateURLString = nil
        if let host = url.host {
            webViewPool.runtime(for: activeTabID)?.coordinator.allowHTTPFallback(forHost: host)
        }
        navigate(to: url, in: activeTabID)
    }

    func retryBlankPage(withoutBlocker: Bool) {
        tabs[activeTabIndex].blankPageSuspected = false
        if withoutBlocker && !isCurrentSiteWhitelisted {
            toggleWhitelistForActiveSite()
        } else {
            reloadOrStop()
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
        tabs[idx].title = tabs[idx].isIncognito ? "Incógnito" : "Inicio"
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].canGoBack = false
        tabs[idx].canGoForward = false
        tabs[idx].errorMessage = nil
        tabs[idx].failedURLString = nil
        tabs[idx].blankPageSuspected = false
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].hasCommittedPage = false
        tabs[idx].hasVideoOnPage = false
        tabs[idx].detectedVideoURLString = nil
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        addressBarText = ""
        AudioSessionController.deactivatePlayback()
        refreshSystemPowerActivity()
        persistTabsSnapshot()
    }

    func toggleDesktopMode() {
        let idx = activeTabIndex
        tabs[idx].isDesktopMode.toggle()
        let isDesktop = tabs[idx].isDesktopMode

        if let runtime = webViewPool.runtime(for: activeTabID) {
            runtime.coordinator.setDesktopMode(isDesktop)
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

    func copyPageDiagnostics() {
        let tab = activeTab
        var headerLines: [String: Any] = [
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
            "osVersion": BrowserIdentity.osVersion,
            "effectiveUserAgent": BrowserIdentity.effectiveUserAgent,
            "isDesktopMode": tab.isDesktopMode,
            "isIncognito": tab.isIncognito,
            "adBlockerEnabled": settings.adBlockerEnabled,
            "isWhitelisted": isCurrentSiteWhitelisted,
            "blockedOnTab": tab.blockedCount,
            "tabURL": tab.urlString ?? ""
        ]

        guard let runtime = webViewPool.runtime(for: tab.id) else {
            if let data = try? JSONSerialization.data(withJSONObject: headerLines, options: .prettyPrinted),
               let json = String(data: data, encoding: .utf8) {
                UIPasteboard.general.string = json
                showToast("Diagnóstico copiado al portapapeles")
            }
            return
        }

        let wv = runtime.webView
        let sv = wv.scrollView
        headerLines["wkWebViewFrame"] = NSCoder.string(for: wv.frame)
        headerLines["contentOffset"] = NSCoder.string(for: sv.contentOffset)
        headerLines["adjustedContentInset"] = NSCoder.string(for: sv.adjustedContentInset)
        headerLines["safeAreaInsets"] = NSCoder.string(for: wv.safeAreaInsets)

        wv.evaluateJavaScript("window.__novaCollectDiagnostics ? window.__novaCollectDiagnostics() : '{}';") { [weak self] result, _ in
            Task { @MainActor in
                var combined = headerLines
                if let domJSON = result as? String,
                   let domData = domJSON.data(using: .utf8),
                   let domObj = try? JSONSerialization.jsonObject(with: domData) {
                    combined["dom"] = domObj
                }
                if let data = try? JSONSerialization.data(withJSONObject: combined, options: .prettyPrinted),
                   let str = String(data: data, encoding: .utf8) {
                    UIPasteboard.general.string = str
                    self?.showToast("Diagnóstico copiado al portapapeles")
                }
            }
        }
    }

    // MARK: - Video Fullscreen, Picture-in-Picture & Downloads

    func triggerNativeVideoFullscreen() {
        guard let runtime = webViewPool.runtime(for: activeTabID) else {
            showToast("Abre un vídeo primero")
            return
        }
        AudioSessionController.activatePlayback()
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
        AudioSessionController.activatePlayback()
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

    func handleStartedWKDownload(_ download: WKDownload, url: URL?, webView: WKWebView? = nil, tabID: UUID? = nil) {
        downloadManager.attachWKDownload(download, initialURL: url, webView: webView)
        showToast("Descargando archivo...")
        if let tabID = tabID {
            closeTabIfItOnlyExistedForDownload(tabID: tabID)
        }
    }

    func handleVideoDetection(tabID: UUID, hasVideo: Bool, directURLString: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].hasVideoOnPage = hasVideo
        tabs[idx].detectedVideoURLString = directURLString
        if tabID == activeTabID {
            if hasVideo {
                AudioSessionController.activatePlayback()
            } else {
                AudioSessionController.deactivatePlayback()
            }
            refreshSystemPowerActivity()
        }
    }

    // MARK: - Password Manager

    func handleCredentialPrompt(tabID: UUID, domain: String, username: String, password: String) {
        guard settings.autoSavePasswords else { return }
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }), !tabs[idx].isIncognito else { return }

        let normalizedDomain = URLResolver.normalizeDomainString(domain)
        guard !BrowserIdentity.isAuthenticationHost(normalizedDomain) else { return }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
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

    func requestTranslateActivePage(to language: TranslationLanguage? = nil) {
        let target = language ?? preferredTranslationLanguage(for: activeTab)
        if !settings.hasSeenTranslationPrivacyNotice {
            pendingTranslationLanguage = target
            return
        }
        translateActivePage(to: target)
    }

    func confirmTranslationPrivacyAndTranslate() {
        let target = pendingTranslationLanguage ?? settings.defaultTranslationLanguage
        pendingTranslationLanguage = nil
        settings.hasSeenTranslationPrivacyNotice = true
        store.saveSettings(settings)
        translateActivePage(to: target)
    }

    func translateActivePage(to language: TranslationLanguage? = nil) {
        let target = language ?? preferredTranslationLanguage(for: activeTab)
        let tabID = activeTabID
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[idx].isStartPage,
              let runtime = webViewPool.runtime(for: tabID) else {
            showToast("Abre una página web para traducir")
            return
        }

        if let host = tabs[idx].currentHost {
            let normalizedHost = URLResolver.normalizeDomainString(host)
            if settings.siteTranslationLanguages[normalizedHost] != target {
                settings.siteTranslationLanguages[normalizedHost] = target
                scheduleDebouncedSettingsSave()
            }
        }

        activeTabTranslationTarget[tabID] = target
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

                self.webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript(
                    "window.__novaApplyTranslations ? window.__novaApplyTranslations(\(payloadJSON)) : 0; if (window.__novaEnableDynamicTranslation) window.__novaEnableDynamicTranslation(true);"
                ) { _, _ in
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

    func handleDynamicTranslationUpdate(tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }),
              tabs[idx].isPageTranslated,
              !tabs[idx].isTranslating,
              let target = activeTabTranslationTarget[tabID],
              let runtime = webViewPool.runtime(for: tabID) else {
            return
        }

        runtime.webView.evaluateJavaScript("window.__novaCollectTranslatableNodes ? window.__novaCollectTranslatableNodes(true) : '[]';") { [weak self] result, _ in
            Task { @MainActor in
                guard let self = self,
                      let jsonStr = result as? String,
                      let data = jsonStr.data(using: .utf8),
                      let nodes = try? JSONDecoder().decode([TranslationTextNode].self, from: data),
                      !nodes.isEmpty else {
                    return
                }
                let translatedMap = await PageTranslatorService.translateNodes(nodes, targetLanguageCode: target.rawValue)
                guard !translatedMap.isEmpty else { return }
                var stringKeyed: [String: String] = [:]
                for (id, val) in translatedMap {
                    stringKeyed[String(id)] = val
                }
                guard let payloadData = try? JSONSerialization.data(withJSONObject: stringKeyed),
                      let payloadJSON = String(data: payloadData, encoding: .utf8) else { return }
                self.webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript(
                    "window.__novaApplyTranslations ? window.__novaApplyTranslations(\(payloadJSON)) : 0;",
                    completionHandler: nil
                )
            }
        }
    }

    func restoreOriginalPage() {
        let tabID = activeTabID
        activeTabTranslationTarget.removeValue(forKey: tabID)
        webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript("window.__novaRestoreOriginalPage ? window.__novaRestoreOriginalPage() : false;", completionHandler: nil)
        if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[idx].isPageTranslated = false
            tabs[idx].translatedLanguageName = nil
            tabs[idx].isTranslating = false
        }
        showToast("Idioma original restaurado")
    }

    // MARK: - Tabs

    func createNewTab(
        url: URL? = nil,
        isIncognito: Bool = false,
        select: Bool = true,
        openerTabID: UUID? = nil
    ) {
        let initialURL: String?
        if let url = url {
            initialURL = url.absoluteString
        } else if settings.homePageMode == .customURL && !isIncognito {
            initialURL = URLResolver.resolveInput(settings.customHomeURLString, searchEngine: settings.searchEngine)?.absoluteString
        } else {
            initialURL = nil
        }

        let resolvedURL = initialURL.flatMap { URL(string: $0) }
        let newTab = BrowserTab(
            title: initialURL == nil ? (isIncognito ? "Incógnito" : "Inicio") : URLResolver.displayTitle(for: resolvedURL, pageTitle: nil),
            urlString: initialURL,
            isIncognito: isIncognito,
            isDesktopMode: settings.defaultDesktopMode,
            openerTabID: openerTabID
        )
        tabs.append(newTab)
        if select {
            activeTabID = newTab.id
            webViewPool.markActiveTab(newTab.id)
            isEditingAddressBar = false
            syncAddressBarToActiveTab()
        }
        persistTabsSnapshot()
    }

    func openLinkInNewTab(url: URL, inheritIncognitoFrom sourceTabID: UUID) {
        let isIncognito = tabs.first(where: { $0.id == sourceTabID })?.isIncognito ?? false
        createNewTab(url: url, isIncognito: isIncognito, select: true, openerTabID: sourceTabID)
    }

    func closeTabIfItOnlyExistedForDownload(tabID: UUID) {
        guard tabs.count > 1,
              let tab = tabs.first(where: { $0.id == tabID }),
              !tab.hasCommittedPage,
              tab.openerTabID != nil else {
            return
        }
        closeTab(tabID)
    }

    func openTabSwitcher() {
        if !activeTab.isStartPage {
            webViewPool.captureThumbnail(for: activeTabID, isIncognito: activeTab.isIncognito) { [weak self] in
                self?.showTabSwitcher = true
            }
        } else {
            showTabSwitcher = true
        }
    }

    func selectTab(_ tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let previousID = activeTabID
        let previousTab = activeTab
        if previousID != tabID, !previousTab.isStartPage {
            webViewPool.captureThumbnail(for: previousID, isIncognito: previousTab.isIncognito)
            webViewPool.storeInteractionState(for: previousID, isIncognito: previousTab.isIncognito)
        }
        tabs[idx].lastAccessedAt = Date()
        activeTabID = tabID
        webViewPool.markActiveTab(tabID)
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        if tabs[idx].hasVideoOnPage {
            AudioSessionController.activatePlayback()
        } else {
            AudioSessionController.deactivatePlayback()
        }
        refreshSystemPowerActivity()
        persistTabsSnapshot()
    }

    func closeTab(_ tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let closingTab = tabs[idx]
        let wasActive = (tabID == activeTabID)

        if !closingTab.isIncognito && !closingTab.isStartPage {
            var archived = closingTab
            archived.isLoading = false
            archived.errorMessage = nil
            archived.blankPageSuspected = false
            recentlyClosedTabs.insert(archived, at: 0)
            if recentlyClosedTabs.count > 10 {
                recentlyClosedTabs.removeLast(recentlyClosedTabs.count - 10)
            }
        }

        tabs.remove(at: idx)
        activeTabTranslationTarget.removeValue(forKey: tabID)

        let remainingIncognito = tabs.filter { $0.isIncognito }.count
        webViewPool.removeRuntime(for: tabID, remainingIncognitoCount: remainingIncognito)

        if tabs.isEmpty {
            let replacement = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
            tabs = [replacement]
            activeTabID = replacement.id
        } else if wasActive {
            if let openerID = closingTab.openerTabID, tabs.contains(where: { $0.id == openerID }) {
                activeTabID = openerID
            } else {
                let nextIndex = min(idx, tabs.count - 1)
                activeTabID = tabs[nextIndex].id
            }
        }

        webViewPool.markActiveTab(activeTabID)
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        if activeTab.hasVideoOnPage {
            AudioSessionController.activatePlayback()
        } else {
            AudioSessionController.deactivatePlayback()
        }
        refreshSystemPowerActivity()
        persistTabsSnapshot()
    }

    func closeTabs(_ targetIDs: Set<UUID>) {
        guard !targetIDs.isEmpty else { return }
        for id in targetIDs where tabs.contains(where: { $0.id == id }) {
            closeTab(id)
        }
    }

    func reopenLastClosedTab() {
        guard !recentlyClosedTabs.isEmpty else { return }
        var restored = recentlyClosedTabs.removeFirst()
        restored.lastAccessedAt = Date()
        tabs.append(restored)
        activeTabID = restored.id
        webViewPool.markActiveTab(restored.id)
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        persistTabsSnapshot()
        showToast("Pestaña reabierta")
    }

    func moveTab(_ sourceID: UUID, before targetID: UUID) {
        guard sourceID != targetID,
              let fromIndex = tabs.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = tabs.firstIndex(where: { $0.id == targetID }),
              tabs[fromIndex].isIncognito == tabs[targetIndex].isIncognito else {
            return
        }
        let item = tabs.remove(at: fromIndex)
        let insertIndex = min(targetIndex, tabs.count)
        tabs.insert(item, at: insertIndex)
        persistTabsSnapshot()
    }

    func closeOtherTabs(keeping keepTabID: UUID) {
        guard let keepTab = tabs.first(where: { $0.id == keepTabID }) else { return }
        let doomedIDs = tabs.filter { $0.id != keepTabID }.map { $0.id }
        let remainingIncognito = keepTab.isIncognito ? 1 : 0
        for id in doomedIDs {
            activeTabTranslationTarget.removeValue(forKey: id)
            webViewPool.removeRuntime(for: id, remainingIncognitoCount: remainingIncognito)
        }
        tabs = [keepTab]
        activeTabID = keepTab.id
        webViewPool.markActiveTab(keepTab.id)
        isEditingAddressBar = false
        syncAddressBarToActiveTab()
        refreshSystemPowerActivity()
        persistTabsSnapshot()
        showToast("Otras pestañas cerradas")
    }

    func closeAllIncognitoTabs() {
        let incognitoIDs = tabs.filter { $0.isIncognito }.map { $0.id }
        for id in incognitoIDs {
            activeTabTranslationTarget.removeValue(forKey: id)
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
        webViewPool.markActiveTab(activeTabID)
        syncAddressBarToActiveTab()
        persistTabsSnapshot()
        showToast("Pestañas privadas cerradas")
    }

    func closeAllTabs() {
        activeTabTranslationTarget.removeAll()
        webViewPool.removeAllRuntimes()
        let fresh = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
        tabs = [fresh]
        activeTabID = fresh.id
        webViewPool.markActiveTab(fresh.id)
        isEditingAddressBar = false
        AudioSessionController.deactivatePlayback()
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
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].blankPageSuspected = false
        tabs[idx].hasVideoOnPage = false
        tabs[idx].detectedVideoURLString = nil
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        tabs[idx].isLoading = true
        activeTabTranslationTarget.removeValue(forKey: tabID)
        if tabID == activeTabID {
            AudioSessionController.deactivatePlayback()
            refreshSystemPowerActivity()
        }
    }

    func handleDidCommitNavigation(tabID: UUID, url: URL?, canGoBack: Bool, canGoForward: Bool) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].hasCommittedPage = true
        tabs[idx].blankPageSuspected = false
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].canGoBack = canGoBack
        tabs[idx].canGoForward = canGoForward
        if let url = url, url.absoluteString != "about:blank" {
            tabs[idx].urlString = url.absoluteString
            if tabID == activeTabID && !isEditingAddressBar {
                addressBarText = url.absoluteString
            }
        }
    }

    func handleDidFinishNavigation(tabID: UUID, url: URL?, title: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].errorMessage = nil
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].hasCommittedPage = true

        if let url = url, url.absoluteString != "about:blank" {
            tabs[idx].urlString = url.absoluteString
            tabs[idx].title = URLResolver.displayTitle(for: url, pageTitle: title)
            if tabID == activeTabID && !isEditingAddressBar {
                addressBarText = url.absoluteString
            }
            if !tabs[idx].isIncognito {
                recordHistory(title: tabs[idx].title, urlString: url.absoluteString)
            }

            if let host = url.host?.lowercased(),
               host == "drive.google.com" || host == "drive.usercontent.google.com" {
                webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript(
                    "window.__novaSubmitDriveDownloadIfPresent ? window.__novaSubmitDriveDownloadIfPresent() : false;"
                ) { [weak self] result, _ in
                    if (result as? Bool) == true {
                        Task { @MainActor in
                            self?.showToast("Confirmando descarga en Google Drive...")
                        }
                    }
                }
            }
        }

        persistTabsSnapshot()
    }

    func handleBlankPageWatchdog(tabID: UUID, isSuspectedBlank: Bool) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if !tabs[idx].isStartPage && tabs[idx].errorMessage == nil {
            tabs[idx].blankPageSuspected = isSuspectedBlank
        }
    }

    func handleDidFailNavigation(tabID: UUID, message: String, failedURLString: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].isLoading = false
        tabs[idx].estimatedProgress = 0
        tabs[idx].blankPageSuspected = false
        tabs[idx].httpFallbackCandidateURLString = nil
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

    // MARK: - Privacy, Storage & Cookies

    func storageBreakdown() -> StorageBreakdown {
        PrivacyDataManager.calculateStorageBreakdown(downloadsDirectory: downloadManager.downloadsDirectory)
    }

    func clearSavedStatesAndThumbs() {
        webViewPool.discardAllSavedStates()
        TabSnapshotStore.shared.removeAll()
        showToast("Miniaturas y estados en caché liberados")
    }

    func fetchWebsiteDataRecords() async -> [WebsiteDataRecordItem] {
        await PrivacyDataManager.fetchWebsiteDataRecords()
    }

    func removeWebsiteDataRecords(_ records: [WKWebsiteDataRecord], completion: @escaping () -> Void) {
        PrivacyDataManager.removeWebsiteDataRecords(records, completion: completion)
    }

    func clearCacheOnly() {
        PrivacyDataManager.clearCacheOnly { [weak self] in
            self?.showToast("Caché web liberada (sesiones conservadas)")
        }
    }

    func clearDataForActiveSite() {
        guard let host = activeTab.currentHost else { return }
        let targetID = activeTabID
        PrivacyDataManager.clearSiteData(forHost: host) { [weak self] in
            self?.showToast("Datos de \(URLResolver.normalizeDomainString(host)) borrados")
            self?.webViewPool.runtime(for: targetID)?.webView.reload()
        }
    }

    func clearCookies() {
        PrivacyDataManager.clearCookies { [weak self] in
            self?.showToast("Cookies eliminadas")
        }
    }

    func clearAllBrowsingData() {
        clearHistory()
        webViewPool.discardAllSavedStates()
        TabSnapshotStore.shared.removeAll()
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
        if enabled && !activeTab.isStartPage {
            pendingReloadTabID = activeTabID
        }
        adBlocker.setEnabled(enabled, whitelistedDomains: settings.whitelistedDomains)
        if !enabled {
            webViewPool.updateContentRuleList(
                nil,
                enabled: false,
                tabs: tabs,
                isWhitelistedHost: { _ in false }
            )
            if !activeTab.isStartPage {
                webViewPool.runtime(for: activeTabID)?.webView.reload()
            }
        }
    }

    func toggleWhitelistForActiveSite() {
        guard let host = activeTab.currentHost else { return }
        let normalized = URLResolver.normalizeDomainString(host)
        if settings.adBlockerEnabled && !activeTab.isStartPage {
            pendingReloadTabID = activeTabID
        }
        if isCurrentSiteWhitelisted {
            removeWhitelistDomain(normalized)
            showToast("Protección activada en \(normalized)")
        } else {
            addWhitelistDomain(normalized)
            showToast("Bloqueador pausado en \(normalized)")
        }
        if !settings.adBlockerEnabled && !activeTab.isStartPage {
            webViewPool.runtime(for: activeTabID)?.webView.reload()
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
        adBlocker.quickFilter.update(upgradeHTTPToHTTPS: settings.upgradeHTTPToHTTPS)
    }

    // MARK: - Persistence & Toast

    func persistTabsSnapshot() {
        let persistable = tabs.filter { !$0.isIncognito }
        let safeActiveID = persistable.contains(where: { $0.id == activeTabID })
            ? activeTabID
            : persistable.first?.id
        store.saveTabsSnapshot(PersistedTabsSnapshot(tabs: persistable, activeTabID: safeActiveID))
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
