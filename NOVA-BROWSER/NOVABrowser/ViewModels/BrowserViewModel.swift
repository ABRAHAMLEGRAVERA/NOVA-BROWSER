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
    @Published var showUncleanExitAlert: Bool = false
    @Published var toastMessage: String? = nil
    @Published var toastActionTitle: String? = nil

    let adBlocker: AdBlockerEngine
    let webViewPool: WebViewPool
    let downloadManager: DownloadManager
    let passwordStore: PasswordStore
    let diagnosticsLogger: NovaDiagnosticsLogger
    private let store: PersistenceStore
    private var cancellables = Set<AnyCancellable>()
    private var toastDismissWorkItem: DispatchWorkItem?
    private var toastActionHandler: (() -> Void)?
    private var settingsSaveWorkItem: DispatchWorkItem?
    private var powerActivityToken: NSObjectProtocol?
    private var pendingReloadTabID: UUID?
    private var pendingPopupDismissSignInURL: URL? = nil
    private var activeTabTranslationTarget: [UUID: TranslationLanguage] = [:]
    private var translationTasks: [UUID: Task<Void, Never>] = [:]
    private var translationTokens: [UUID: UUID] = [:]
    private var lastDynamicTranslateAt: [UUID: Date] = [:]

    init(
        store: PersistenceStore = PersistenceStore(),
        prepareAdBlocker: Bool = true,
        diagnosticsLogger: NovaDiagnosticsLogger = .shared
    ) {
        self.store = store
        self.diagnosticsLogger = diagnosticsLogger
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
        self.showUncleanExitAlert = diagnosticsLogger.didDetectUncleanPreviousExit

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
        if let first = tabs.first {
            return first
        }
        return BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
    }

    var activeTabIndex: Int? {
        if let idx = tabs.firstIndex(where: { $0.id == activeTabID }) {
            return idx
        }
        return tabs.isEmpty ? nil : 0
    }

    private func updateActiveTab(_ mutate: (inout BrowserTab) -> Void) {
        guard let idx = activeTabIndex else { return }
        mutate(&tabs[idx])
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

    /// The translator always targets Spanish: one tap, no language questions.
    func preferredTranslationLanguage(for tab: BrowserTab) -> TranslationLanguage {
        .spanish
    }

    /// One-tap translate button: translates to Spanish, or restores the original if already translated.
    func toggleTranslation() {
        if activeTab.isPageTranslated {
            restoreOriginalPage()
        } else if !activeTab.isTranslating {
            requestTranslateActivePage()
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
                    reason: "Active video playback or download in \(AppIdentity.displayName)"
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
        diagnosticsLogger.markCleanExit(
            reason: "willResignActive",
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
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
        diagnosticsLogger.markCleanExit(
            reason: "didEnterBackground",
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
    }

    func handleAppDidBecomeActive() {
        diagnosticsLogger.markRunning()
        diagnosticsLogger.recordBreadcrumb(
            action: "primer_plano",
            rawURL: activeTab.urlString,
            isIncognito: activeTab.isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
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
        guard !delegate.isClosed else { return }
        closePopupSession()
        let session = WebPopupSession(webView: webView, parentTabID: parentTabID, initialURL: initialURL)
        session.delegateProxy = delegate
        delegate.attachSession(session)
        activePopupSession = session
        let isIncognito = tabs.first(where: { $0.id == parentTabID })?.isIncognito ?? false
        diagnosticsLogger.recordBreadcrumb(
            action: "abrir_popup",
            rawURL: initialURL?.absoluteString,
            isIncognito: isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
    }

    func closePopupSession() {
        if let session = activePopupSession {
            // Complete and dismiss any pending JS/media panels BEFORE nilling delegates or stopping WebView.
            session.delegateProxy?.invalidateObservers()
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
            DispatchQueue.main.async { [weak self] in
                self?.pendingSystemBrowserSignInURL = deferredURL
            }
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

    func openPendingSignInInSafari(explicitURL: URL? = nil) {
        let target = explicitURL ?? pendingSystemBrowserSignInURL
        pendingSystemBrowserSignInURL = nil
        guard let url = target else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    func openActiveTabInSafari() {
        guard let url = activeTab.currentURL else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    func dismissUnsupportedWebNotice() {
        updateActiveTab { $0.unsupportedWebNotice = nil }
    }

    // MARK: - WebView Runtime

    func ensureRuntime(for tab: BrowserTab) -> WebTabRuntime {
        let isWhitelisted = adBlocker.isDomainWhitelisted(tab.currentHost, whitelistedDomains: settings.whitelistedDomains)
        return webViewPool.getOrCreateRuntime(
            for: tab,
            adBlockerRuleList: adBlocker.compiledRuleList,
            settings: settings,
            isWhitelisted: isWhitelisted
        ) { tabID in
            WebViewCoordinator(tabID: tabID, viewModel: self, adBlockFilter: self.adBlocker.quickFilter)
        }
    }

    func refreshInjectedScriptsOnLiveTabs() {
        webViewPool.updateScriptFeatureFlags(settings)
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

        cancelTranslation(for: tabID)
        tabs[idx].urlString = url.absoluteString
        tabs[idx].errorMessage = nil
        tabs[idx].failedURLString = nil
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].unsupportedWebNotice = nil
        tabs[idx].blankPageSuspected = false
        tabs[idx].isLoading = true
        tabs[idx].estimatedProgress = 0.08
        tabs[idx].isPageTranslated = false
        tabs[idx].translatedLanguageName = nil
        tabs[idx].isTranslating = false
        tabs[idx].pendingCredentialSave = nil
        tabs[idx].lastAccessedAt = Date()
        diagnosticsLogger.clearJSErrors(for: tabID)
        diagnosticsLogger.recordBreadcrumb(
            action: "navegar",
            rawURL: url.absoluteString,
            isIncognito: tabs[idx].isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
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
        guard let idx = activeTabIndex else { return }
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].errorMessage = nil
        tabs[idx].blankPageSuspected = false
        let currentTab = tabs[idx]
        guard !currentTab.isStartPage else { return }

        let runtime = webViewPool.runtime(for: currentTab.id) ?? ensureRuntime(for: currentTab)
        let webView = runtime.webView
        guard webView.canGoBack else {
            tabs[idx].canGoBack = false
            tabs[idx].canGoForward = webView.canGoForward
            return
        }

        cancelTranslation(for: currentTab.id)
        diagnosticsLogger.recordBreadcrumb(
            action: "atras",
            rawURL: currentTab.urlString,
            isIncognito: currentTab.isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
        if webView.backForwardList.backItem?.url.absoluteString == "about:blank",
           let realItem = webView.backForwardList.backList.reversed().first(where: { $0.url.absoluteString != "about:blank" }) {
            webView.go(to: realItem)
        } else {
            webView.goBack()
        }
        tabs[idx].canGoBack = webView.canGoBack
        tabs[idx].canGoForward = webView.canGoForward
    }

    func goForward() {
        guard let idx = activeTabIndex else { return }
        tabs[idx].httpFallbackCandidateURLString = nil
        tabs[idx].errorMessage = nil
        tabs[idx].blankPageSuspected = false
        let currentTab = tabs[idx]
        guard !currentTab.isStartPage else { return }

        let runtime = webViewPool.runtime(for: currentTab.id) ?? ensureRuntime(for: currentTab)
        let webView = runtime.webView
        guard webView.canGoForward else {
            tabs[idx].canGoBack = webView.canGoBack
            tabs[idx].canGoForward = false
            return
        }

        cancelTranslation(for: currentTab.id)
        diagnosticsLogger.recordBreadcrumb(
            action: "adelante",
            rawURL: currentTab.urlString,
            isIncognito: currentTab.isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
        if webView.backForwardList.forwardItem?.url.absoluteString == "about:blank",
           let realItem = webView.backForwardList.forwardList.first(where: { $0.url.absoluteString != "about:blank" }) {
            webView.go(to: realItem)
        } else {
            webView.goForward()
        }
        tabs[idx].canGoBack = webView.canGoBack
        tabs[idx].canGoForward = webView.canGoForward
    }

    func reloadOrStop() {
        guard let idx = activeTabIndex, !tabs[idx].isStartPage else { return }
        let tabID = tabs[idx].id
        tabs[idx].httpFallbackCandidateURLString = nil
        if let runtime = webViewPool.runtime(for: tabID) {
            if tabs[idx].isLoading {
                runtime.webView.stopLoading()
                tabs[idx].isLoading = false
                tabs[idx].estimatedProgress = 0
            } else if tabs[idx].errorMessage != nil,
                      let failed = tabs[idx].failedURLString,
                      let url = URL(string: failed) {
                navigate(to: url, in: tabID)
            } else {
                tabs[idx].errorMessage = nil
                tabs[idx].blankPageSuspected = false
                runtime.webView.reload()
            }
        } else if let url = tabs[idx].currentURL {
            navigate(to: url, in: tabID)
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
        guard let idx = activeTabIndex,
              let candidate = tabs[idx].httpFallbackCandidateURLString,
              let url = URL(string: candidate) else {
            return
        }
        let tabID = tabs[idx].id
        tabs[idx].httpFallbackCandidateURLString = nil
        if let host = url.host {
            webViewPool.runtime(for: tabID)?.coordinator.allowHTTPFallback(forHost: host)
        }
        navigate(to: url, in: tabID)
    }

    func retryBlankPage(withoutBlocker: Bool) {
        updateActiveTab { $0.blankPageSuspected = false }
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
        guard let idx = activeTabIndex else { return }
        let tabID = tabs[idx].id
        cancelTranslation(for: tabID)
        webViewPool.runtime(for: tabID)?.webView.stopLoading()
        webViewPool.removeRuntime(for: tabID, remainingIncognitoCount: incognitoTabsCount)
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
        guard let idx = activeTabIndex else { return }
        tabs[idx].isDesktopMode.toggle()
        let isDesktop = tabs[idx].isDesktopMode
        let tabID = tabs[idx].id
        let isStart = tabs[idx].isStartPage

        if let runtime = webViewPool.runtime(for: tabID) {
            runtime.coordinator.setDesktopMode(isDesktop)
            runtime.webView.customUserAgent = isDesktop ? BrowserIdentity.desktopUserAgent : nil
            if !isStart {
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

    private func redactedURLForDiagnostics(_ raw: String?) -> String {
        guard let raw = raw, !raw.isEmpty else { return "" }
        guard let comps = URLComponents(string: raw), let host = comps.host else {
            return ""
        }
        let scheme = comps.scheme ?? "https"
        let path = comps.path.isEmpty ? "/" : comps.path
        return "\(scheme)://\(host)\(path)"
    }

    func copyPageDiagnostics() {
        let tab = activeTab
        let availMem = NovaDiagnosticsLogger.availableMemoryBytes()
        let tabJSErrors = diagnosticsLogger.jsErrors(for: tab.id).map { err in
            [
                "type": err.type,
                "message": err.message,
                "source": err.source,
                "line": err.line
            ] as [String: Any]
        }

        var headerLines: [String: Any] = [
            "appName": AppIdentity.displayName,
            "appVersion": AppIdentity.marketingVersion,
            "appBuild": AppIdentity.buildNumber,
            "osVersion": BrowserIdentity.osVersion,
            "availableMemoryBytes": availMem,
            "availableMemoryMB": availMem / (1024 * 1024),
            "liveWebViews": webViewPool.liveWebViewsCount,
            "effectiveUserAgent": BrowserIdentity.effectiveUserAgent,
            "isDesktopMode": tab.isDesktopMode,
            "isIncognito": tab.isIncognito,
            "adBlockerEnabled": settings.adBlockerEnabled,
            "isWhitelisted": isCurrentSiteWhitelisted,
            "blockedOnTab": tab.blockedCount,
            "canGoBack": tab.canGoBack,
            "canGoForward": tab.canGoForward,
            "tabOriginPath": tab.isIncognito ? "(privada)" : redactedURLForDiagnostics(tab.urlString),
            "jsErrors": tabJSErrors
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
        headerLines["pendingJSPanels"] = runtime.coordinator.pendingPanels.count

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

    // MARK: - Diagnostics & log.txt Export

    func acknowledgeUncleanExitAlert() {
        showUncleanExitAlert = false
        diagnosticsLogger.acknowledgeUncleanExitAlert()
    }

    func copyBreadcrumbsLog() {
        UIPasteboard.general.string = diagnosticsLogger.breadcrumbsLogText()
        showToast("Rastro de actividad copiado")
    }

    func copyCrashDiagnostics() {
        UIPasteboard.general.string = diagnosticsLogger.crashDiagnosticsText()
        showToast("Registro de fallos copiado")
    }

    func copyFullLogToClipboard() {
        let fullText = diagnosticsLogger.generateFullLogText(
            liveWebViewCount: webViewPool.liveWebViewsCount,
            normalTabsCount: normalTabsCount,
            incognitoTabsCount: incognitoTabsCount,
            settings: settings
        )
        UIPasteboard.general.string = fullText
        showToast("Registro completo copiado")
    }

    func createExportLogFileURL() -> URL? {
        let url = diagnosticsLogger.writeExportLogFile(
            liveWebViewCount: webViewPool.liveWebViewsCount,
            normalTabsCount: normalTabsCount,
            incognitoTabsCount: incognitoTabsCount,
            settings: settings
        )
        if url != nil {
            diagnosticsLogger.recordBreadcrumb(
                action: "exportar_log",
                rawURL: nil,
                isIncognito: false,
                liveWebViewCount: webViewPool.liveWebViewsCount,
                details: "log.txt generado"
            )
        }
        return url
    }

    func generateAndExportLogFile() {
        guard let url = createExportLogFileURL() else {
            showToast("No se pudo generar log.txt")
            return
        }
        shareFileURL = url
        showShareSheet = true
        showToast("log.txt generado")
    }

    func recordJavaScriptError(tabID: UUID, type: String, message: String, source: String?, line: Int) {
        let tab = tabs.first(where: { $0.id == tabID })
        let host = tab?.currentHost
        let isIncognito = tab?.isIncognito ?? false
        diagnosticsLogger.recordJSError(
            tabID: tabID,
            host: host,
            isIncognito: isIncognito,
            type: type,
            message: message,
            source: source,
            line: line,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )

        if let idx = tabs.firstIndex(where: { $0.id == tabID }),
           BrowserIdentity.looksLikeUnsupportedModernJS(message) {
            let lowerHost = (host ?? "").lowercased()
            let lowerSource = (source ?? "").lowercased()
            if lowerHost.contains("chatgpt.com") || lowerHost.contains("openai.com") || lowerSource.contains("oaistatic.com") {
                tabs[idx].unsupportedWebNotice = "Este sitio necesita funciones que iPadOS 15 no ofrece (\(type))."
                diagnosticsLogger.recordBreadcrumb(
                    action: "incompatibilidad_webkit15",
                    rawURL: tabs[idx].urlString,
                    isIncognito: isIncognito,
                    liveWebViewCount: webViewPool.liveWebViewsCount,
                    details: "\(type): \(message)"
                )
            }
        }
    }

    func recordWebProcessTermination(tabID: UUID, rawURL: String?, isPopup: Bool, recoveryAction: String) {
        let isIncognito = tabs.first(where: { $0.id == tabID })?.isIncognito ?? false
        diagnosticsLogger.recordWebProcessTermination(
            rawURL: rawURL,
            isIncognito: isIncognito,
            isPopup: isPopup,
            liveWebViewCount: webViewPool.liveWebViewsCount,
            recoveryAction: recoveryAction
        )
    }

    func logPopupDecision(allowed: Bool, targetURL: URL?, tabID: UUID, reason: String) {
        let isIncognito = tabs.first(where: { $0.id == tabID })?.isIncognito ?? false
        diagnosticsLogger.recordBreadcrumb(
            action: allowed ? "abrir_popup" : "popup_bloqueado",
            rawURL: targetURL?.absoluteString,
            isIncognito: isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount,
            details: reason
        )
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
        let isIncognito = tabID.flatMap { id in tabs.first(where: { $0.id == id })?.isIncognito } ?? false
        diagnosticsLogger.recordBreadcrumb(
            action: "descargar",
            rawURL: url?.absoluteString,
            isIncognito: isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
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
        guard let idx = activeTabIndex,
              let pending = tabs[idx].pendingCredentialSave else { return }
        passwordStore.saveCredential(domain: pending.domain, username: pending.username, password: pending.password)
        tabs[idx].pendingCredentialSave = nil
        showToast("Contraseña guardada para \(pending.domain)")
    }

    func dismissPendingCredential() {
        updateActiveTab { $0.pendingCredentialSave = nil }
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

    func cancelTranslation(for tabID: UUID) {
        translationTasks[tabID]?.cancel()
        translationTasks.removeValue(forKey: tabID)
        translationTokens.removeValue(forKey: tabID)
        activeTabTranslationTarget.removeValue(forKey: tabID)
        lastDynamicTranslateAt.removeValue(forKey: tabID)
        if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[idx].isTranslating = false
        }
    }

    func requestTranslateActivePage(to language: TranslationLanguage? = nil) {
        let target = TranslationLanguage.spanish
        if !settings.hasSeenTranslationPrivacyNotice {
            DispatchQueue.main.async { [weak self] in
                self?.pendingTranslationLanguage = target
            }
            return
        }
        translateActivePage(to: target)
    }

    func confirmTranslationPrivacyAndTranslate(language explicitLanguage: TranslationLanguage? = nil) {
        _ = explicitLanguage
        let target = TranslationLanguage.spanish
        pendingTranslationLanguage = nil
        settings.hasSeenTranslationPrivacyNotice = true
        store.saveSettings(settings)
        translateActivePage(to: target)
    }

    func translateActivePage(to language: TranslationLanguage? = nil) {
        let target = TranslationLanguage.spanish
        let tabID = activeTabID
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[idx].isStartPage,
              let runtime = webViewPool.runtime(for: tabID) else {
            showToast("Abre una página web para traducir")
            return
        }

        diagnosticsLogger.recordBreadcrumb(
            action: "traducir",
            rawURL: tabs[idx].urlString,
            isIncognito: tabs[idx].isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount,
            details: "destino=\(target.rawValue)"
        )

        if let host = tabs[idx].currentHost {
            let normalizedHost = URLResolver.normalizeDomainString(host)
            if settings.siteTranslationLanguages[normalizedHost] != target {
                settings.siteTranslationLanguages[normalizedHost] = target
                scheduleDebouncedSettingsSave()
            }
        }

        cancelTranslation(for: tabID)
        let jobToken = UUID()
        let expectedURL = tabs[idx].urlString
        let targetWebView = runtime.webView
        translationTokens[tabID] = jobToken
        activeTabTranslationTarget[tabID] = target
        tabs[idx].isTranslating = true

        translationTasks[tabID] = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.translationTokens[tabID] == jobToken {
                    self.translationTasks.removeValue(forKey: tabID)
                }
            }

            let (rawCollectResult, collectError) = await self.evaluateJSAsync(
                "window.__novaCollectTranslatableNodes ? window.__novaCollectTranslatableNodes(true) : '[]';",
                on: targetWebView
            )
            guard !Task.isCancelled,
                  self.isTranslationJobValid(tabID: tabID, token: jobToken, expectedURL: expectedURL, webView: targetWebView) else {
                return
            }

            if collectError != nil {
                self.finishTranslationWithFailure(
                    tabID: tabID,
                    token: jobToken,
                    toast: "No se pudo leer el contenido de esta página"
                )
                return
            }

            guard let jsonStr = rawCollectResult as? String,
                  let data = jsonStr.data(using: .utf8),
                  let nodes = try? JSONDecoder().decode([TranslationTextNode].self, from: data),
                  !nodes.isEmpty else {
                self.finishTranslationWithFailure(
                    tabID: tabID,
                    token: jobToken,
                    toast: "No se encontró texto traducible en esta página"
                )
                return
            }

            let outcome = await PageTranslatorService.translateNodesOutcome(nodes, targetLanguageCode: target.rawValue)
            guard !Task.isCancelled,
                  self.isTranslationJobValid(tabID: tabID, token: jobToken, expectedURL: expectedURL, webView: targetWebView) else {
                return
            }

            switch outcome {
            case .cancelled:
                if let currentIdx = self.tabs.firstIndex(where: { $0.id == tabID }) {
                    self.tabs[currentIdx].isTranslating = false
                }
                return
            case .noTranslatableText:
                self.finishTranslationWithFailure(
                    tabID: tabID,
                    token: jobToken,
                    toast: "No se encontró texto traducible en esta página"
                )
                return
            case .failed:
                self.finishTranslationWithFailure(
                    tabID: tabID,
                    token: jobToken,
                    toast: "No se pudo conectar con el traductor"
                )
                return
            case .translated(let translatedMap):
                let applied = await self.applyTranslatedMapInChunks(
                    translatedMap,
                    tabID: tabID,
                    token: jobToken,
                    expectedURL: expectedURL,
                    webView: targetWebView,
                    enableDynamicAfterward: true
                )
                guard !Task.isCancelled,
                      self.isTranslationJobValid(tabID: tabID, token: jobToken, expectedURL: expectedURL, webView: targetWebView) else {
                    return
                }
                guard applied else {
                    self.finishTranslationWithFailure(
                        tabID: tabID,
                        token: jobToken,
                        toast: "No se pudo aplicar la traducción en esta página"
                    )
                    return
                }

                if let currentIdx = self.tabs.firstIndex(where: { $0.id == tabID }) {
                    self.tabs[currentIdx].isTranslating = false
                    self.tabs[currentIdx].isPageTranslated = true
                    self.tabs[currentIdx].translatedLanguageName = target.displayName
                }
                if self.activeTabID == tabID {
                    self.showToast("Página traducida a \(target.displayName)")
                }
            }
        }
    }

    func handleDynamicTranslationUpdate(tabID: UUID) {
        guard translationTasks[tabID] == nil,
              let idx = tabs.firstIndex(where: { $0.id == tabID }),
              !tabs[idx].isStartPage,
              tabs[idx].isPageTranslated,
              !tabs[idx].isTranslating,
              let target = activeTabTranslationTarget[tabID],
              let jobToken = translationTokens[tabID],
              let runtime = webViewPool.runtime(for: tabID) else {
            return
        }

        let now = Date()
        if let lastRun = lastDynamicTranslateAt[tabID], now.timeIntervalSince(lastRun) < 2.0 {
            return
        }
        lastDynamicTranslateAt[tabID] = now

        let expectedURL = tabs[idx].urlString
        let targetWebView = runtime.webView

        translationTasks[tabID] = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.translationTokens[tabID] == jobToken {
                    self.translationTasks.removeValue(forKey: tabID)
                }
            }

            let (rawCollectResult, collectError) = await self.evaluateJSAsync(
                "window.__novaCollectTranslatableNodes ? window.__novaCollectTranslatableNodes(true) : '[]';",
                on: targetWebView
            )
            guard collectError == nil,
                  !Task.isCancelled,
                  self.isTranslationJobValid(tabID: tabID, token: jobToken, expectedURL: expectedURL, webView: targetWebView),
                  let jsonStr = rawCollectResult as? String,
                  let data = jsonStr.data(using: .utf8),
                  let nodes = try? JSONDecoder().decode([TranslationTextNode].self, from: data),
                  !nodes.isEmpty else {
                return
            }

            let outcome = await PageTranslatorService.translateNodesOutcome(nodes, targetLanguageCode: target.rawValue)
            guard !Task.isCancelled,
                  self.isTranslationJobValid(tabID: tabID, token: jobToken, expectedURL: expectedURL, webView: targetWebView),
                  case .translated(let translatedMap) = outcome else {
                return
            }

            _ = await self.applyTranslatedMapInChunks(
                translatedMap,
                tabID: tabID,
                token: jobToken,
                expectedURL: expectedURL,
                webView: targetWebView,
                enableDynamicAfterward: false
            )
        }
    }

    func restoreOriginalPage() {
        let tabID = activeTabID
        cancelTranslation(for: tabID)
        webViewPool.runtime(for: tabID)?.webView.evaluateJavaScript(
            "window.__novaRestoreOriginalPage ? window.__novaRestoreOriginalPage() : false;",
            completionHandler: nil
        )
        if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[idx].isPageTranslated = false
            tabs[idx].translatedLanguageName = nil
            tabs[idx].isTranslating = false
        }
        showToast("Idioma original restaurado")
    }

    private func isTranslationJobValid(
        tabID: UUID,
        token: UUID,
        expectedURL: String?,
        webView: WKWebView
    ) -> Bool {
        guard translationTokens[tabID] == token,
              let tab = tabs.first(where: { $0.id == tabID }),
              !tab.isStartPage,
              tab.urlString == expectedURL,
              let runtime = webViewPool.runtime(for: tabID),
              runtime.webView === webView else {
            return false
        }
        return true
    }

    private func finishTranslationWithFailure(tabID: UUID, token: UUID, toast: String) {
        guard translationTokens[tabID] == token else { return }
        translationTokens.removeValue(forKey: tabID)
        activeTabTranslationTarget.removeValue(forKey: tabID)
        if let currentIdx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[currentIdx].isTranslating = false
        }
        if activeTabID == tabID {
            showToast(toast)
        }
    }

    private func evaluateJSAsync(_ script: String, on webView: WKWebView) async -> (Any?, Error?) {
        await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { result, error in
                continuation.resume(returning: (result, error))
            }
        }
    }

    private func escapeJSONForJS(_ rawJSON: String) -> String {
        rawJSON
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    private func applyTranslatedMapInChunks(
        _ translatedMap: [Int: String],
        tabID: UUID,
        token: UUID,
        expectedURL: String?,
        webView: WKWebView,
        enableDynamicAfterward: Bool
    ) async -> Bool {
        let sortedPairs = translatedMap.sorted { $0.key < $1.key }
        let chunkSize = 60
        var offset = 0

        while offset < sortedPairs.count {
            if Task.isCancelled || !isTranslationJobValid(tabID: tabID, token: token, expectedURL: expectedURL, webView: webView) {
                return false
            }

            let upper = min(offset + chunkSize, sortedPairs.count)
            var chunkDict: [String: String] = [:]
            chunkDict.reserveCapacity(upper - offset)
            for pair in sortedPairs[offset..<upper] {
                chunkDict[String(pair.key)] = pair.value
            }

            guard let payloadData = try? JSONSerialization.data(withJSONObject: chunkDict),
                  let rawJSON = String(data: payloadData, encoding: .utf8) else {
                return false
            }

            let safeJSON = escapeJSONForJS(rawJSON)
            let isLastChunk = (upper == sortedPairs.count)
            let dynamicSuffix = (enableDynamicAfterward && isLastChunk && settings.enableDynamicTranslator)
                ? " if (window.__novaEnableDynamicTranslation) window.__novaEnableDynamicTranslation(true);"
                : ""
            let script = "window.__novaApplyTranslations ? window.__novaApplyTranslations(\(safeJSON)) : 0;\(dynamicSuffix)"

            let (_, applyError) = await evaluateJSAsync(script, on: webView)
            if applyError != nil {
                return false
            }
            offset = upper
        }

        return true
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
        diagnosticsLogger.recordBreadcrumb(
            action: "cambiar_pestana",
            rawURL: tabs[idx].urlString,
            isIncognito: tabs[idx].isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )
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
        var canUndoClosedTab = false

        if !closingTab.isIncognito && !closingTab.isStartPage {
            var archived = closingTab
            archived.isLoading = false
            archived.errorMessage = nil
            archived.blankPageSuspected = false
            recentlyClosedTabs.insert(archived, at: 0)
            if recentlyClosedTabs.count > 10 {
                recentlyClosedTabs.removeLast(recentlyClosedTabs.count - 10)
            }
            canUndoClosedTab = true
        }

        tabs.remove(at: idx)
        cancelTranslation(for: tabID)
        diagnosticsLogger.clearJSErrors(for: tabID)

        let remainingIncognito = tabs.filter { $0.isIncognito }.count
        webViewPool.removeRuntime(for: tabID, remainingIncognitoCount: remainingIncognito)

        diagnosticsLogger.recordBreadcrumb(
            action: "cerrar_pestana",
            rawURL: closingTab.urlString,
            isIncognito: closingTab.isIncognito,
            liveWebViewCount: webViewPool.liveWebViewsCount
        )

        if tabs.isEmpty {
            let replacement = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
            tabs = [replacement]
            activeTabID = replacement.id
        } else if wasActive {
            if let openerID = closingTab.openerTabID, tabs.contains(where: { $0.id == openerID }) {
                activeTabID = openerID
            } else if let mru = tabs.max(by: { $0.lastAccessedAt < $1.lastAccessedAt }) {
                activeTabID = mru.id
            } else {
                activeTabID = tabs[0].id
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

        if canUndoClosedTab {
            showToast("Pestaña cerrada", actionTitle: "Deshacer") { [weak self] in
                self?.reopenLastClosedTab()
            }
        }
    }

    func closeTabs(_ targetIDs: Set<UUID>) {
        guard !targetIDs.isEmpty else { return }
        let doomedTabs = tabs.filter { targetIDs.contains($0.id) }
        guard !doomedTabs.isEmpty else { return }

        let activeWasClosed = targetIDs.contains(activeTabID)
        let activeClosingTab = doomedTabs.first { $0.id == activeTabID }
        var closedNormalCount = 0

        for tab in doomedTabs.reversed() {
            if !tab.isIncognito && !tab.isStartPage {
                var archived = tab
                archived.isLoading = false
                archived.errorMessage = nil
                archived.blankPageSuspected = false
                recentlyClosedTabs.insert(archived, at: 0)
                closedNormalCount += 1
            }
        }
        if recentlyClosedTabs.count > 10 {
            recentlyClosedTabs.removeLast(recentlyClosedTabs.count - 10)
        }

        tabs.removeAll { targetIDs.contains($0.id) }
        let remainingIncognito = tabs.filter { $0.isIncognito }.count
        for tab in doomedTabs {
            cancelTranslation(for: tab.id)
            diagnosticsLogger.clearJSErrors(for: tab.id)
            webViewPool.removeRuntime(for: tab.id, remainingIncognitoCount: remainingIncognito)
        }

        diagnosticsLogger.recordBreadcrumb(
            action: "cerrar_lote",
            rawURL: nil,
            isIncognito: doomedTabs.allSatisfy { $0.isIncognito },
            liveWebViewCount: webViewPool.liveWebViewsCount,
            details: "cerradas=\(doomedTabs.count)"
        )

        if tabs.isEmpty {
            let replacement = BrowserTab(title: "Inicio", isDesktopMode: settings.defaultDesktopMode)
            tabs = [replacement]
            activeTabID = replacement.id
        } else if activeWasClosed {
            if let openerID = activeClosingTab?.openerTabID, tabs.contains(where: { $0.id == openerID }) {
                activeTabID = openerID
            } else if let mru = tabs.max(by: { $0.lastAccessedAt < $1.lastAccessedAt }) {
                activeTabID = mru.id
            } else {
                activeTabID = tabs[0].id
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

        if doomedTabs.count == 1 && closedNormalCount == 1 {
            showToast("Pestaña cerrada", actionTitle: "Deshacer") { [weak self] in
                self?.reopenLastClosedTab()
            }
        } else {
            showToast("\(doomedTabs.count) pestañas cerradas")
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
            cancelTranslation(for: id)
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
            cancelTranslation(for: id)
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
        for id in Array(translationTasks.keys) {
            cancelTranslation(for: id)
        }
        translationTasks.removeAll()
        translationTokens.removeAll()
        activeTabTranslationTarget.removeAll()
        lastDynamicTranslateAt.removeAll()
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

    func handleWebViewURLChange(
        tabID: UUID?,
        url: URL?,
        canGoBack: Bool? = nil,
        canGoForward: Bool? = nil
    ) {
        guard let tabID = tabID, let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if let canGoBack = canGoBack {
            tabs[idx].canGoBack = canGoBack
        }
        if let canGoForward = canGoForward {
            tabs[idx].canGoForward = canGoForward
        }
        guard let url = url else { return }
        let abs = url.absoluteString
        if abs != "about:blank" {
            let didChangeURL = (tabs[idx].urlString != abs)
            if didChangeURL {
                cancelTranslation(for: tabID)
                tabs[idx].isPageTranslated = false
                tabs[idx].translatedLanguageName = nil
                tabs[idx].isTranslating = false
                tabs[idx].errorMessage = nil
                tabs[idx].blankPageSuspected = false
                tabs[idx].httpFallbackCandidateURLString = nil
                tabs[idx].urlString = abs
                if !tabs[idx].isIncognito && !tabs[idx].isLoading {
                    scheduleSPAHistoryRecord(tabID: tabID, urlString: abs)
                }
            }
            if tabID == activeTabID && !isEditingAddressBar {
                addressBarText = abs
            }
        }
    }

    private var spaHistoryTasks: [UUID: Task<Void, Never>] = [:]
    private var lastViewportWasNarrow: Bool?

    /// Single-page sites (YouTube Shorts, feeds) change the address without loading a page. Record each
    /// address the user actually stays on for a moment, so history entries open the right short.
    private func scheduleSPAHistoryRecord(tabID: UUID, urlString: String) {
        spaHistoryTasks[tabID]?.cancel()
        spaHistoryTasks[tabID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self = self,
                  let idx = self.tabs.firstIndex(where: { $0.id == tabID }),
                  self.tabs[idx].urlString == urlString,
                  !self.tabs[idx].isIncognito,
                  !self.tabs[idx].isLoading,
                  let url = URL(string: urlString) else { return }
            var title = URLResolver.displayTitle(
                for: url,
                pageTitle: self.webViewPool.runtime(for: tabID)?.webView.title
            )
            if let host = url.host?.lowercased(), host.hasSuffix("youtube.com"), url.path.hasPrefix("/shorts/") {
                title = "YouTube Short"
            }
            self.recordHistory(title: title, urlString: urlString)
            self.spaHistoryTasks[tabID] = nil
        }
    }

    /// Google Search needs a different content mode in portrait vs landscape; reload once when that flips.
    func viewportWidthChanged(_ width: CGFloat) {
        let narrow = width < 900
        let previous = lastViewportWasNarrow
        lastViewportWasNarrow = narrow
        guard let previous = previous, previous != narrow,
              let idx = activeTabIndex,
              !tabs[idx].isDesktopMode,
              WebViewCoordinator.isGoogleSearchURL(tabs[idx].currentURL) else { return }
        webViewPool.runtime(for: tabs[idx].id)?.webView.reload()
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
        cancelTranslation(for: tabID)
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
        webViewPool.updateScriptFeatureFlags(settings)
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
        let before = settings
        mutate(&settings)
        store.saveSettings(settings)
        adBlocker.quickFilter.update(upgradeHTTPToHTTPS: settings.upgradeHTTPToHTTPS)
        if before.enableYouTubeScripts != settings.enableYouTubeScripts
            || before.enableDynamicTranslator != settings.enableDynamicTranslator
            || before.enableBlobDownloadCapture != settings.enableBlobDownloadCapture
            || before.enablePasswordAutofill != settings.enablePasswordAutofill
            || before.videoPerformanceMode != settings.videoPerformanceMode {
            webViewPool.updateScriptFeatureFlags(settings)
        }
    }

    // MARK: - Persistence & Toast

    func persistTabsSnapshot() {
        let persistable = tabs.filter { !$0.isIncognito }
        let safeActiveID = persistable.contains(where: { $0.id == activeTabID })
            ? activeTabID
            : persistable.first?.id
        store.saveTabsSnapshot(PersistedTabsSnapshot(tabs: persistable, activeTabID: safeActiveID))
    }

    func showToast(
        _ message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        toastDismissWorkItem?.cancel()
        toastActionHandler = action
        withAnimation(.easeInOut(duration: 0.18)) {
            toastMessage = message
            toastActionTitle = actionTitle
        }
        let duration = (actionTitle != nil && action != nil) ? 4.0 : 2.2
        let workItem = DispatchWorkItem { [weak self] in
            withAnimation(.easeInOut(duration: 0.2)) {
                self?.toastMessage = nil
                self?.toastActionTitle = nil
                self?.toastActionHandler = nil
            }
        }
        toastDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    func triggerToastAction() {
        toastDismissWorkItem?.cancel()
        let action = toastActionHandler
        withAnimation(.easeInOut(duration: 0.15)) {
            toastMessage = nil
            toastActionTitle = nil
            toastActionHandler = nil
        }
        action?()
    }
}
