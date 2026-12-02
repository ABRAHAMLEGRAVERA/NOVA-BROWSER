import SwiftUI
import UIKit
import WebKit

private final class OnceBox<Value> {
    private let lock = NSLock()
    private var completed = false
    private let handler: (Value) -> Void

    init(_ handler: @escaping (Value) -> Void) {
        self.handler = handler
    }

    func complete(with value: Value) {
        lock.lock()
        let shouldRun = !completed
        completed = true
        lock.unlock()
        if shouldRun {
            handler(value)
        }
    }
}

final class PendingJSPanelRegistry {
    private let lock = NSLock()
    private var entries: [UUID: (alert: UIAlertController?, dismissHandler: () -> Void)] = [:]

    var count: Int {
        lock.lock()
        let c = entries.count
        lock.unlock()
        return c
    }

    func register(alert: UIAlertController?, dismissHandler: @escaping () -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        entries[id] = (alert, dismissHandler)
        lock.unlock()
        return id
    }

    func updateAlert(_ alert: UIAlertController, for id: UUID) {
        lock.lock()
        if let existing = entries[id] {
            entries[id] = (alert, existing.dismissHandler)
        }
        lock.unlock()
    }

    func remove(id: UUID) {
        lock.lock()
        entries.removeValue(forKey: id)
        lock.unlock()
    }

    func cancelAllPending() {
        lock.lock()
        let snapshot = Array(entries.values)
        entries.removeAll()
        lock.unlock()

        for item in snapshot {
            item.dismissHandler()
            if let alert = item.alert {
                UIWindowScenePresenter.runOnMain {
                    if alert.presentingViewController != nil && !alert.isBeingDismissed {
                        alert.dismiss(animated: false)
                    }
                }
            }
        }
    }
}

private enum UIWindowScenePresenter {
    static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        var current = root
        while let presented = current?.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    static func canPresent(from vc: UIViewController) -> Bool {
        !vc.isBeingDismissed
            && !vc.isBeingPresented
            && vc.viewIfLoaded?.window != nil
            && vc.presentedViewController == nil
    }

    static func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    static func presentJavaScriptAlert(
        title: String,
        message: String,
        registry: PendingJSPanelRegistry,
        completion: @escaping () -> Void
    ) {
        let once = OnceBox<Void> { _ in completion() }
        let token = registry.register(alert: nil) {
            once.complete(with: ())
        }
        runOnMain {
            guard let presenter = topMostViewController(), canPresent(from: presenter) else {
                registry.remove(id: token)
                once.complete(with: ())
                return
            }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Aceptar", style: .default) { _ in
                registry.remove(id: token)
                once.complete(with: ())
            })
            registry.updateAlert(alert, for: token)
            presenter.present(alert, animated: true)
        }
    }

    static func presentJavaScriptConfirm(
        title: String,
        message: String,
        registry: PendingJSPanelRegistry,
        completion: @escaping (Bool) -> Void
    ) {
        let once = OnceBox<Bool>(completion)
        let token = registry.register(alert: nil) {
            once.complete(with: false)
        }
        runOnMain {
            guard let presenter = topMostViewController(), canPresent(from: presenter) else {
                registry.remove(id: token)
                once.complete(with: false)
                return
            }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in
                registry.remove(id: token)
                once.complete(with: false)
            })
            alert.addAction(UIAlertAction(title: "Aceptar", style: .default) { _ in
                registry.remove(id: token)
                once.complete(with: true)
            })
            registry.updateAlert(alert, for: token)
            presenter.present(alert, animated: true)
        }
    }

    static func presentJavaScriptPrompt(
        title: String,
        prompt: String,
        defaultText: String?,
        registry: PendingJSPanelRegistry,
        completion: @escaping (String?) -> Void
    ) {
        let once = OnceBox<String?>(completion)
        let token = registry.register(alert: nil) {
            once.complete(with: nil)
        }
        runOnMain {
            guard let presenter = topMostViewController(), canPresent(from: presenter) else {
                registry.remove(id: token)
                once.complete(with: nil)
                return
            }
            let alert = UIAlertController(title: title, message: prompt, preferredStyle: .alert)
            alert.addTextField { textField in
                textField.text = defaultText
            }
            alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in
                registry.remove(id: token)
                once.complete(with: nil)
            })
            alert.addAction(UIAlertAction(title: "Aceptar", style: .default) { _ in
                registry.remove(id: token)
                once.complete(with: alert.textFields?.first?.text)
            })
            registry.updateAlert(alert, for: token)
            presenter.present(alert, animated: true)
        }
    }

    static func presentMediaPermissionAlert(
        host: String,
        mediaName: String,
        registry: PendingJSPanelRegistry,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let once = OnceBox<WKPermissionDecision>(decisionHandler)
        let token = registry.register(alert: nil) {
            once.complete(with: .deny)
        }
        runOnMain {
            guard let presenter = topMostViewController(), canPresent(from: presenter) else {
                registry.remove(id: token)
                once.complete(with: .deny)
                return
            }
            let alert = UIAlertController(
                title: "Permiso multimedia",
                message: "\(host) solicita acceso a \(mediaName).",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "No permitir", style: .cancel) { _ in
                registry.remove(id: token)
                once.complete(with: .deny)
            })
            alert.addAction(UIAlertAction(title: "Permitir", style: .default) { _ in
                registry.remove(id: token)
                once.complete(with: .grant)
            })
            registry.updateAlert(alert, for: token)
            presenter.present(alert, animated: true)
        }
    }
}

final class WebViewHostContainer: UIView {
    weak var currentWebView: WKWebView?

    override func layoutSubviews() {
        super.layoutSubviews()
        if let wv = currentWebView, wv.frame != bounds {
            wv.frame = bounds
        }
    }

    func display(webView: WKWebView) {
        if currentWebView === webView {
            if webView.frame != bounds {
                webView.frame = bounds
            }
            return
        }
        UIView.performWithoutAnimation {
            currentWebView?.removeFromSuperview()
            currentWebView = webView

            webView.scrollView.contentInsetAdjustmentBehavior = .never
            webView.translatesAutoresizingMaskIntoConstraints = true
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.frame = bounds
            addSubview(webView)
            setNeedsLayout()
            layoutIfNeeded()
        }
    }
}

final class WebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let tabID: UUID
    private weak var viewModel: BrowserViewModel?
    private let adBlockFilter: AdBlockQuickFilter

    private var titleObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var progressObservation: NSKeyValueObservation?
    private var loadingObservation: NSKeyValueObservation?
    private var canGoBackObservation: NSKeyValueObservation?
    private var canGoForwardObservation: NSKeyValueObservation?

    private let desktopLock = NSLock()
    private var desktopModeEnabled: Bool = false

    private var crashRecoveryTimestamps: [Date] = []
    private var upgradedHTTPSURLs: Set<String> = []
    private var httpFallbackHosts: Set<String> = []
    private var blankCheckToken: UUID?
    private var pendingPopupDelegates: [ObjectIdentifier: PopupWebViewDelegate] = [:]
    let pendingPanels = PendingJSPanelRegistry()

    init(tabID: UUID, viewModel: BrowserViewModel, adBlockFilter: AdBlockQuickFilter) {
        self.tabID = tabID
        self.viewModel = viewModel
        self.adBlockFilter = adBlockFilter
        super.init()
    }

    deinit {
        invalidateObservers()
    }

    func setDesktopMode(_ enabled: Bool) {
        desktopLock.lock()
        desktopModeEnabled = enabled
        desktopLock.unlock()
    }

    func isDesktopModeEnabled() -> Bool {
        desktopLock.lock()
        let val = desktopModeEnabled
        desktopLock.unlock()
        return val
    }

    func allowHTTPFallback(forHost host: String) {
        let clean = URLResolver.normalizeDomainString(host)
        if !clean.isEmpty {
            httpFallbackHosts.insert(clean)
        }
    }

    func attachObservers(to webView: WKWebView) {
        invalidateObservers()
        let currentTabID = self.tabID

        titleObservation = webView.observe(\.title, options: [.new]) { [weak self] _, change in
            let title = change.newValue ?? nil
            Task { @MainActor in
                self?.viewModel?.handleWebViewTitleChange(tabID: currentTabID, title: title)
            }
        }

        urlObservation = webView.observe(\.url, options: [.new]) { [weak self, weak webView] _, change in
            let url = change.newValue ?? nil
            let canBack = webView?.canGoBack
            let canFwd = webView?.canGoForward
            Task { @MainActor in
                self?.viewModel?.handleWebViewURLChange(
                    tabID: currentTabID,
                    url: url,
                    canGoBack: canBack,
                    canGoForward: canFwd
                )
            }
        }

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            let progress = change.newValue ?? 0
            Task { @MainActor in
                self?.viewModel?.handleWebViewProgress(tabID: currentTabID, progress: progress)
            }
        }

        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self, weak webView] _, change in
            let isLoading = change.newValue ?? false
            let canBack = webView?.canGoBack
            let canFwd = webView?.canGoForward
            Task { @MainActor in
                self?.viewModel?.handleWebViewLoading(tabID: currentTabID, isLoading: isLoading)
                if let canBack = canBack, let canFwd = canFwd {
                    self?.viewModel?.handleWebViewHistoryFlags(tabID: currentTabID, canGoBack: canBack, canGoForward: canFwd)
                }
            }
        }

        canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self, weak webView] _, change in
            let canBack = change.newValue ?? false
            let canFwd = webView?.canGoForward ?? false
            Task { @MainActor in
                self?.viewModel?.handleWebViewHistoryFlags(tabID: currentTabID, canGoBack: canBack, canGoForward: canFwd)
            }
        }

        canGoForwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self, weak webView] _, change in
            let canFwd = change.newValue ?? false
            let canBack = webView?.canGoBack ?? false
            Task { @MainActor in
                self?.viewModel?.handleWebViewHistoryFlags(tabID: currentTabID, canGoBack: canBack, canGoForward: canFwd)
            }
        }
    }

    func invalidateObservers() {
        blankCheckToken = nil
        pendingPanels.cancelAllPending()
        pendingPopupDelegates.values.forEach { $0.invalidateObservers() }
        pendingPopupDelegates.removeAll()
        titleObservation?.invalidate()
        urlObservation?.invalidate()
        progressObservation?.invalidate()
        loadingObservation?.invalidate()
        canGoBackObservation?.invalidate()
        canGoForwardObservation?.invalidate()

        titleObservation = nil
        urlObservation = nil
        progressObservation = nil
        loadingObservation = nil
        canGoBackObservation = nil
        canGoForwardObservation = nil
    }

    // MARK: - WKScriptMessageHandler
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        let currentTabID = self.tabID
        if message.name == "novaTracker",
           let body = message.body as? [String: Any],
           let count = body["count"] as? Int,
           count > 0 {
            Task { @MainActor in
                self.viewModel?.recordBlockedItems(tabID: currentTabID, count: count)
            }
            return
        }

        if message.name == "novaVideo",
           let body = message.body as? [String: Any] {
            let hasVideo = (body["hasVideo"] as? Bool) ?? false
            let directURL = body["directURL"] as? String
            Task { @MainActor in
                self.viewModel?.handleVideoDetection(tabID: currentTabID, hasVideo: hasVideo, directURLString: directURL)
            }
            return
        }

        if message.name == "novaBlobDownload",
           let body = message.body as? [String: Any] {
            Task { @MainActor in
                self.viewModel?.downloadManager.handleBlobMessage(body)
                if (body["action"] as? String) == "start" {
                    self.viewModel?.showToast("Descargando archivo...")
                }
            }
            return
        }

        if message.name == "novaJSError",
           let body = message.body as? [String: Any],
           let msg = body["message"] as? String {
            let errType = (body["type"] as? String) ?? "error"
            let source = body["source"] as? String
            let line = (body["line"] as? Int) ?? 0
            Task { @MainActor in
                self.viewModel?.recordJavaScriptError(
                    tabID: currentTabID,
                    type: errType,
                    message: msg,
                    source: source,
                    line: line
                )
            }
            return
        }

        if message.name == "novaPageEvent",
           let body = message.body as? [String: Any],
           let type = body["type"] as? String {
            if type == "saveCredentialPrompt",
               let domain = body["domain"] as? String,
               let username = body["username"] as? String,
               let password = body["password"] as? String {
                Task { @MainActor in
                    self.viewModel?.handleCredentialPrompt(
                        tabID: currentTabID,
                        domain: domain,
                        username: username,
                        password: password
                    )
                }
            } else if type == "dynamicTranslationNeeded" {
                Task { @MainActor in
                    self.viewModel?.handleDynamicTranslationUpdate(tabID: currentTabID)
                }
            }
        }
    }

    // MARK: - WKNavigationDelegate
    static func isGoogleSearchURL(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        let isGoogle = host == "google.com" || host.hasPrefix("www.google.") || host.hasPrefix("google.")
        guard isGoogle else { return false }
        let path = url?.path ?? "/"
        return path == "/" || path.isEmpty || path.hasPrefix("/search") || path.hasPrefix("/webhp")
    }

    static func prefersMobileLayoutForGoogleSearch(url: URL?, viewWidth: CGFloat) -> Bool {
        guard viewWidth > 0, viewWidth < 900 else { return false }
        return isGoogleSearchURL(url)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = true
        if isDesktopModeEnabled() {
            preferences.preferredContentMode = .desktop
        } else if Self.prefersMobileLayoutForGoogleSearch(url: navigationAction.request.url, viewWidth: webView.bounds.width) {
            // Google Search in portrait: the desktop-class layout is wider than the 768 pt screen and shows up
            // shifted to the right. Ask for the responsive (mobile) layout for that site only, in portrait only.
            preferences.preferredContentMode = .mobile
        } else {
            preferences.preferredContentMode = .recommended
        }

        guard let url = navigationAction.request.url else {
            decisionHandler(.allow, preferences)
            return
        }

        if !URLResolver.isWebScheme(url) {
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            decisionHandler(.cancel, preferences)
            return
        }

        let currentTabID = self.tabID
        let currentHost = webView.url?.host
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        if isMainFrame, BrowserIdentity.looksLikeEmbeddedSignInRejection(url) {
            Task { @MainActor in
                self.viewModel?.offerSystemBrowserSignIn(for: url, tabID: currentTabID)
            }
            decisionHandler(.cancel, preferences)
            return
        }

        if adBlockFilter.shouldBlockNavigationURL(url, currentHost: currentHost, isMainFrame: isMainFrame) {
            Task { @MainActor in
                self.viewModel?.recordBlockedItems(tabID: currentTabID, count: 1)
            }
            decisionHandler(.cancel, preferences)
            return
        }

        if isMainFrame,
           navigationAction.navigationType != .backForward,
           url.scheme?.lowercased() == "http",
           let rawHost = url.host?.lowercased(),
           !httpFallbackHosts.contains(URLResolver.normalizeDomainString(rawHost)),
           !Self.isLocalOrIPHost(rawHost),
           adBlockFilter.shouldUpgradeHTTPToHTTPS(),
           var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.scheme = "https"
            if let httpsURL = comps.url {
                upgradedHTTPSURLs.insert(httpsURL.absoluteString)
                decisionHandler(.cancel, preferences)
                var req = URLRequest(url: httpsURL)
                req.cachePolicy = navigationAction.request.cachePolicy
                webView.load(req)
                return
            }
        }

        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }

        if navigationAction.targetFrame == nil {
            if adBlockFilter.shouldBlockPopupURL(url, sourceHost: currentHost) {
                Task { @MainActor in
                    self.viewModel?.recordBlockedItems(tabID: currentTabID, count: 1)
                }
                decisionHandler(.cancel, preferences)
                return
            }
            Task { @MainActor in
                self.viewModel?.openLinkInNewTab(url: url, inheritIncognitoFrom: currentTabID)
            }
            decisionHandler(.cancel, preferences)
            return
        }

        decisionHandler(.allow, preferences)
    }

    private static func isLocalOrIPHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".")
        return octets.count == 4 && octets.allSatisfy { Int($0) != nil }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let currentTabID = self.tabID

        if let http = navigationResponse.response as? HTTPURLResponse,
           navigationResponse.isForMainFrame,
           http.statusCode == 403,
           BrowserIdentity.looksLikeEmbeddedSignInRejection(navigationResponse.response.url) {
            let targetURL = navigationResponse.response.url ?? webView.url
            Task { @MainActor in
                self.viewModel?.offerSystemBrowserSignIn(for: targetURL, tabID: currentTabID)
            }
            decisionHandler(.cancel)
            return
        }

        let mime = (navigationResponse.response.mimeType ?? "").lowercased()
        let ext = navigationResponse.response.url?.pathExtension.lowercased() ?? ""
        let isStreamingMediaManifest = mime.contains("mpegurl")
            || mime.contains("dash+xml")
            || ext == "m3u8"
            || ext == "mpd"
            || ext == "vtt"

        if isStreamingMediaManifest {
            decisionHandler(.allow)
            return
        }

        if let http = navigationResponse.response as? HTTPURLResponse {
            let disposition = (http.allHeaderFields["Content-Disposition"] as? String)?.lowercased() ?? ""
            if disposition.contains("attachment") {
                decisionHandler(.download)
                return
            }
        }

        if navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        let url = navigationAction.request.url
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleStartedWKDownload(download, url: url, webView: webView, tabID: currentTabID)
        }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        let url = navigationResponse.response.url
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleStartedWKDownload(download, url: url, webView: webView, tabID: currentTabID)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        blankCheckToken = nil
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleDidStartNavigation(tabID: currentTabID)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        let currentTabID = self.tabID
        let url = webView.url
        let canBack = webView.canGoBack
        let canFwd = webView.canGoForward
        Task { @MainActor in
            self.viewModel?.handleDidCommitNavigation(tabID: currentTabID, url: url, canGoBack: canBack, canGoForward: canFwd)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        crashRecoveryTimestamps.removeAll()
        let currentTabID = self.tabID
        let title = webView.title
        let url = webView.url
        let canBack = webView.canGoBack
        let canFwd = webView.canGoForward
        Task { @MainActor in
            self.viewModel?.handleWebViewHistoryFlags(tabID: currentTabID, canGoBack: canBack, canGoForward: canFwd)
            self.viewModel?.handleDidFinishNavigation(tabID: currentTabID, url: url, title: title)
        }
        scheduleBlankPageChecksIfEnabled(for: webView)
    }

    private func scheduleBlankPageChecksIfEnabled(for webView: WKWebView) {
        guard let url = webView.url, url.absoluteString != "about:blank" else { return }
        let token = UUID()
        blankCheckToken = token
        let currentTabID = self.tabID

        for delay in [3.5, 9.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                guard let self = self,
                      self.blankCheckToken == token,
                      let wv = webView,
                      !wv.isLoading else { return }

                Task { @MainActor [weak self, weak wv] in
                    guard let self = self,
                          let wv = wv,
                          self.viewModel?.settings.enableBlankPageDetection == true else {
                        return
                    }

                    let probeJS = """
                    (function() {
                        var type = (document.contentType || '').toLowerCase();
                        if (type && type.indexOf('html') === -1) return { html: false, empty: false };
                        var body = document.body;
                        if (!body) return { html: true, empty: true };
                        var text = (body.innerText || '').trim();
                        var media = body.querySelector('video, canvas, iframe, img, svg, embed, object');
                        return { html: true, empty: (text.length === 0 && !media && body.children.length === 0) };
                    })();
                    """
                    wv.evaluateJavaScript(probeJS) { [weak self] result, _ in
                        guard let self = self, self.blankCheckToken == token else { return }
                        guard let dict = result as? [String: Any],
                              (dict["html"] as? Bool) == true else { return }
                        let isEmpty = (dict["empty"] as? Bool) ?? false
                        Task { @MainActor in
                            self.viewModel?.handleBlankPageWatchdog(tabID: currentTabID, isSuspectedBlank: isEmpty)
                        }
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if let failingURLString = nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String,
           upgradedHTTPSURLs.remove(failingURLString) != nil,
           HTTPSUpgradePolicy.disposition(for: nsError) == .offerUnencryptedFallback,
           var comps = URLComponents(string: failingURLString),
           comps.host != nil {
            comps.scheme = "http"
            if let httpURL = comps.url {
                let currentTabID = self.tabID
                let httpString = httpURL.absoluteString
                Task { @MainActor in
                    self.viewModel?.handleHTTPSUpgradeUnavailable(tabID: currentTabID, unencryptedURLString: httpString)
                }
                return
            }
        }
        handleLoadError(error, failingURL: webView.url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error, failingURL: webView.url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pendingPanels.cancelAllPending()
        let now = Date()
        crashRecoveryTimestamps = crashRecoveryTimestamps.filter { now.timeIntervalSince($0) < 25.0 }
        let currentTabID = self.tabID
        let currentURL = webView.url?.absoluteString

        if !crashRecoveryTimestamps.isEmpty {
            Task { @MainActor in
                self.viewModel?.recordWebProcessTermination(
                    tabID: currentTabID,
                    rawURL: currentURL,
                    isPopup: false,
                    recoveryAction: "mostrar_error"
                )
                self.viewModel?.handleDidFailNavigation(
                    tabID: currentTabID,
                    message: "Esta página se detuvo por memoria limitada o incompatibilidad de WebKit. Puedes reintentar, volver atrás o abrirla en Safari.",
                    failedURLString: currentURL
                )
            }
            return
        }
        crashRecoveryTimestamps.append(now)
        Task { @MainActor in
            self.viewModel?.recordWebProcessTermination(
                tabID: currentTabID,
                rawURL: currentURL,
                isPopup: false,
                recoveryAction: currentURL != nil ? "recargar_webview" : "recargar_respaldo"
            )
        }
        if webView.url != nil {
            webView.reload()
        } else {
            Task { @MainActor in
                self.viewModel?.reloadCurrentTabFallback(tabID: currentTabID)
            }
        }
    }

    private func handleLoadError(_ error: Error, failingURL: URL?) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }
        let failedString = (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String) ?? failingURL?.absoluteString
        let message = error.localizedDescription
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleDidFailNavigation(tabID: currentTabID, message: message, failedURLString: failedString)
        }
    }

    // MARK: - WKUIDelegate
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let targetURL = navigationAction.request.url
        let sourceHost = webView.url?.host
        let currentTabID = self.tabID

        if adBlockFilter.shouldBlockPopupURL(targetURL, sourceHost: sourceHost) {
            Task { @MainActor in
                self.viewModel?.recordBlockedItems(tabID: currentTabID, count: 1)
                self.viewModel?.logPopupDecision(allowed: false, targetURL: targetURL, tabID: currentTabID, reason: "adblock")
            }
            return nil
        }

        // Standard new-window links outside strict login providers open cleanly as a linked tab
        if navigationAction.navigationType == .linkActivated,
           let url = targetURL,
           let host = url.host,
           !BrowserIdentity.isLoginHost(host) {
            Task { @MainActor in
                self.viewModel?.openLinkInNewTab(url: url, inheritIncognitoFrom: currentTabID)
            }
            return nil
        }

        // Strict Phase 3.1: Unrequested script popups only allowed for about:blank/nil, login hosts, or same registrable domain
        if !BrowserIdentity.shouldAllowScriptPopup(targetURL: targetURL, sourceHost: sourceHost) {
            Task { @MainActor in
                self.viewModel?.recordBlockedItems(tabID: currentTabID, count: 1)
                self.viewModel?.logPopupDecision(allowed: false, targetURL: targetURL, tabID: currentTabID, reason: "dominio_no_autorizado")
            }
            return nil
        }

        guard self.viewModel != nil else {
            return nil
        }

        // Create a real linked WKWebView preserving window.opener, postMessage(), about:blank initialization, and window.close().
        // Delegates are attached and retained synchronously before returning so no early navigation events are missed.
        let popupWebView = WKWebView(frame: .zero, configuration: configuration)
        popupWebView.customUserAgent = webView.customUserAgent
        popupWebView.allowsBackForwardNavigationGestures = true
        popupWebView.scrollView.contentInsetAdjustmentBehavior = .never
        popupWebView.isOpaque = true
        popupWebView.backgroundColor = .systemBackground

        let popupDelegate = PopupWebViewDelegate(
            webView: popupWebView,
            parentTabID: currentTabID,
            viewModel: self.viewModel,
            adBlockFilter: adBlockFilter
        )
        let delegateKey = ObjectIdentifier(popupDelegate)
        pendingPopupDelegates[delegateKey] = popupDelegate
        popupWebView.navigationDelegate = popupDelegate
        popupWebView.uiDelegate = popupDelegate

        Task { @MainActor [weak self] in
            self?.pendingPopupDelegates.removeValue(forKey: delegateKey)
            guard !popupDelegate.isClosed else { return }
            self?.viewModel?.presentPopupSession(
                webView: popupWebView,
                delegate: popupDelegate,
                initialURL: targetURL,
                parentTabID: currentTabID
            )
        }
        return popupWebView
    }

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let mediaName: String
        switch type {
        case .camera: mediaName = "la cámara"
        case .microphone: mediaName = "el micrófono"
        case .cameraAndMicrophone: mediaName = "la cámara y el micrófono"
        @unknown default: mediaName = "cámara/micrófono"
        }

        UIWindowScenePresenter.presentMediaPermissionAlert(
            host: origin.host,
            mediaName: mediaName,
            registry: pendingPanels,
            decisionHandler: decisionHandler
        )
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        UIWindowScenePresenter.presentJavaScriptAlert(
            title: frame.request.url?.host ?? AppIdentity.displayName,
            message: message,
            registry: pendingPanels,
            completion: completionHandler
        )
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        UIWindowScenePresenter.presentJavaScriptConfirm(
            title: frame.request.url?.host ?? "Confirmar",
            message: message,
            registry: pendingPanels,
            completion: completionHandler
        )
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        UIWindowScenePresenter.presentJavaScriptPrompt(
            title: frame.request.url?.host ?? "Entrada",
            prompt: prompt,
            defaultText: defaultText,
            registry: pendingPanels,
            completion: completionHandler
        )
    }
}

final class PopupWebViewDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    private weak var session: WebPopupSession?
    private weak var viewModel: BrowserViewModel?
    private let adBlockFilter: AdBlockQuickFilter
    private let parentTabID: UUID
    private var titleObs: NSKeyValueObservation?
    private var urlObs: NSKeyValueObservation?
    private var loadingObs: NSKeyValueObservation?
    private var hasCommittedContent: Bool = false
    private var crashTimestamps: [Date] = []
    private(set) var isClosed: Bool = false
    let pendingPanels = PendingJSPanelRegistry()

    init(
        webView: WKWebView,
        parentTabID: UUID,
        viewModel: BrowserViewModel?,
        adBlockFilter: AdBlockQuickFilter
    ) {
        self.parentTabID = parentTabID
        self.viewModel = viewModel
        self.adBlockFilter = adBlockFilter
        super.init()

        titleObs = webView.observe(\.title, options: [.initial, .new]) { [weak self] _, change in
            let t = (change.newValue ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor [weak self] in
                if let t = t, !t.isEmpty {
                    self?.session?.title = t
                }
            }
        }
        urlObs = webView.observe(\.url, options: [.initial, .new]) { [weak self] _, change in
            let abs = change.newValue??.absoluteString
            Task { @MainActor [weak self] in
                if let abs = abs, abs != "about:blank" {
                    self?.session?.urlString = abs
                }
            }
        }
        loadingObs = webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] _, change in
            let loading = change.newValue ?? false
            Task { @MainActor [weak self] in
                self?.session?.isLoading = loading
            }
        }
    }

    @MainActor
    func attachSession(_ session: WebPopupSession) {
        self.session = session
    }

    func invalidateObservers() {
        isClosed = true
        pendingPanels.cancelAllPending()
        titleObs?.invalidate()
        urlObs?.invalidate()
        loadingObs?.invalidate()
        titleObs = nil
        urlObs = nil
        loadingObs = nil
    }

    deinit {
        invalidateObservers()
    }

    func webViewDidClose(_ webView: WKWebView) {
        isClosed = true
        Task { @MainActor in
            self.viewModel?.closePopupSession()
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasCommittedContent = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        crashTimestamps.removeAll()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handlePopupLoadError(error, webView: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handlePopupLoadError(error, webView: webView)
    }

    private func handlePopupLoadError(_ error: Error, webView: WKWebView) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }
        let failingURL = (nsError.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:)) ?? webView.url
        if BrowserIdentity.looksLikeEmbeddedSignInRejection(failingURL) {
            Task { @MainActor in
                self.viewModel?.queueSystemBrowserSignInAfterPopupDismiss(for: failingURL)
                self.viewModel?.closePopupSession()
            }
            return
        }
        let message = error.localizedDescription
        Task { @MainActor in
            self.viewModel?.showToast(message)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let targetURL = navigationAction.request.url
        let sourceHost = webView.url?.host
        let tabID = self.parentTabID

        if adBlockFilter.shouldBlockPopupURL(targetURL, sourceHost: sourceHost) {
            Task { @MainActor in
                self.viewModel?.recordBlockedItems(tabID: tabID, count: 1)
            }
            return nil
        }

        if BrowserIdentity.looksLikeEmbeddedSignInRejection(targetURL) {
            Task { @MainActor in
                self.viewModel?.queueSystemBrowserSignInAfterPopupDismiss(for: targetURL)
                self.viewModel?.closePopupSession()
            }
            return nil
        }

        if let url = targetURL, URLResolver.isWebScheme(url) {
            if navigationAction.navigationType == .linkActivated,
               let host = url.host,
               !BrowserIdentity.isAuthenticationHost(host) {
                Task { @MainActor in
                    self.viewModel?.closePopupSession()
                    self.viewModel?.openLinkInNewTab(url: url, inheritIncognitoFrom: tabID)
                }
            } else if navigationAction.request.httpBody == nil {
                webView.load(navigationAction.request)
            }
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if !URLResolver.isWebScheme(url) {
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            decisionHandler(.cancel)
            return
        }
        if BrowserIdentity.looksLikeEmbeddedSignInRejection(url) {
            Task { @MainActor in
                self.viewModel?.queueSystemBrowserSignInAfterPopupDismiss(for: url)
                self.viewModel?.closePopupSession()
            }
            decisionHandler(.cancel)
            return
        }
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        if let http = navigationResponse.response as? HTTPURLResponse,
           navigationResponse.isForMainFrame,
           http.statusCode == 403,
           BrowserIdentity.looksLikeEmbeddedSignInRejection(navigationResponse.response.url) {
            let targetURL = navigationResponse.response.url ?? webView.url
            Task { @MainActor in
                self.viewModel?.queueSystemBrowserSignInAfterPopupDismiss(for: targetURL)
                self.viewModel?.closePopupSession()
            }
            decisionHandler(.cancel)
            return
        }

        let mime = (navigationResponse.response.mimeType ?? "").lowercased()
        let ext = navigationResponse.response.url?.pathExtension.lowercased() ?? ""
        let isStreamingMediaManifest = mime.contains("mpegurl")
            || mime.contains("dash+xml")
            || ext == "m3u8"
            || ext == "mpd"
            || ext == "vtt"

        if isStreamingMediaManifest {
            decisionHandler(.allow)
            return
        }

        if let http = navigationResponse.response as? HTTPURLResponse {
            let disposition = (http.allHeaderFields["Content-Disposition"] as? String)?.lowercased() ?? ""
            if disposition.contains("attachment") {
                decisionHandler(.download)
                return
            }
        }

        if navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        let url = navigationAction.request.url
        let shouldClosePopup = !hasCommittedContent
        Task { @MainActor in
            self.viewModel?.handleStartedWKDownload(download, url: url, webView: webView, tabID: nil)
            if shouldClosePopup {
                self.viewModel?.closePopupSession()
            }
        }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        let url = navigationResponse.response.url
        let shouldClosePopup = !hasCommittedContent
        Task { @MainActor in
            self.viewModel?.handleStartedWKDownload(download, url: url, webView: webView, tabID: nil)
            if shouldClosePopup {
                self.viewModel?.closePopupSession()
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pendingPanels.cancelAllPending()
        let now = Date()
        crashTimestamps = crashTimestamps.filter { now.timeIntervalSince($0) < 15.0 }
        let currentURL = webView.url?.absoluteString
        let tabID = self.parentTabID
        if crashTimestamps.isEmpty && webView.url != nil {
            crashTimestamps.append(now)
            Task { @MainActor in
                self.viewModel?.recordWebProcessTermination(
                    tabID: tabID,
                    rawURL: currentURL,
                    isPopup: true,
                    recoveryAction: "recargar_popup"
                )
            }
            webView.reload()
        } else {
            Task { @MainActor in
                self.viewModel?.recordWebProcessTermination(
                    tabID: tabID,
                    rawURL: currentURL,
                    isPopup: true,
                    recoveryAction: "cerrar_popup"
                )
                self.viewModel?.closePopupSession()
                self.viewModel?.showToast("La ventana emergente superó la memoria disponible del iPad")
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        UIWindowScenePresenter.presentJavaScriptAlert(
            title: frame.request.url?.host ?? AppIdentity.displayName,
            message: message,
            registry: pendingPanels,
            completion: completionHandler
        )
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        UIWindowScenePresenter.presentJavaScriptConfirm(
            title: frame.request.url?.host ?? "Confirmar",
            message: message,
            registry: pendingPanels,
            completion: completionHandler
        )
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        UIWindowScenePresenter.presentJavaScriptPrompt(
            title: frame.request.url?.host ?? "Entrada",
            prompt: prompt,
            defaultText: defaultText,
            registry: pendingPanels,
            completion: completionHandler
        )
    }
}

struct WebViewRepresentable: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel
    let tab: BrowserTab

    func makeUIView(context: Context) -> WebViewHostContainer {
        WebViewHostContainer()
    }

    func updateUIView(_ uiView: WebViewHostContainer, context: Context) {
        let runtime = viewModel.ensureRuntime(for: tab)
        uiView.display(webView: runtime.webView)

        if !runtime.hasLoadedInitialURL,
           !runtime.didRestoreInteractionState,
           runtime.webView.url == nil,
           runtime.webView.backForwardList.currentItem == nil,
           let url = tab.currentURL {
            runtime.hasLoadedInitialURL = true
            var request = URLRequest(url: url)
            request.cachePolicy = .useProtocolCachePolicy
            runtime.webView.load(request)
        } else {
            let canBack = runtime.webView.canGoBack
            let canFwd = runtime.webView.canGoForward
            if tab.canGoBack != canBack || tab.canGoForward != canFwd {
                let targetID = tab.id
                Task { @MainActor in
                    viewModel.handleWebViewHistoryFlags(tabID: targetID, canGoBack: canBack, canGoForward: canFwd)
                }
            }
        }
    }
}

struct PopupWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WebViewHostContainer {
        WebViewHostContainer()
    }

    func updateUIView(_ uiView: WebViewHostContainer, context: Context) {
        uiView.display(webView: webView)
    }
}
