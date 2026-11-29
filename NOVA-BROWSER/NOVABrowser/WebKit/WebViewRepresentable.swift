import SwiftUI
import UIKit
import WebKit

/// Runs a closure that needs MainActor isolation synchronously. WebKit delegate callbacks are always delivered
/// on the main thread; this is only used where WebKit demands a synchronous answer (e.g. createWebViewWith).
@inline(__always)
private func assumeMainActor<T>(_ operation: @MainActor () -> T) -> T {
    precondition(Thread.isMainThread, "Expected to run on the main thread")
    return withoutActuallyEscaping(operation) { fn in
        unsafeBitCast(fn, to: (() -> T).self)()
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
            // Frame-based layout only: mixing Auto Layout constraints with manual frame assignment made
            // the web view fight itself during rotation / Split View changes.
            webView.translatesAutoresizingMaskIntoConstraints = true
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.frame = bounds
            addSubview(webView)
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

    init(tabID: UUID, viewModel: BrowserViewModel, adBlockFilter: AdBlockQuickFilter) {
        self.tabID = tabID
        self.viewModel = viewModel
        self.adBlockFilter = adBlockFilter
        super.init()
    }

    deinit {
        invalidateObservers()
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

        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, change in
            let url = change.newValue ?? nil
            Task { @MainActor in
                self?.viewModel?.handleWebViewURLChange(tabID: currentTabID, url: url)
            }
        }

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            let progress = change.newValue ?? 0
            Task { @MainActor in
                self?.viewModel?.handleWebViewProgress(tabID: currentTabID, progress: progress)
            }
        }

        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, change in
            let isLoading = change.newValue ?? false
            Task { @MainActor in
                self?.viewModel?.handleWebViewLoading(tabID: currentTabID, isLoading: isLoading)
            }
        }

        canGoBackObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] view, change in
            let canBack = change.newValue ?? false
            Task { @MainActor in
                self?.viewModel?.handleWebViewHistoryFlags(tabID: currentTabID, canGoBack: canBack, canGoForward: view.canGoForward)
            }
        }

        canGoForwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] view, change in
            let canFwd = change.newValue ?? false
            Task { @MainActor in
                self?.viewModel?.handleWebViewHistoryFlags(tabID: currentTabID, canGoBack: view.canGoBack, canGoForward: canFwd)
            }
        }
    }

    func invalidateObservers() {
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
            }
        }
    }

    // MARK: - WKNavigationDelegate
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let currentTabID = self.tabID

        // Per-tab desktop/mobile mode is applied through the real WebKit content mode (not only the UA string),
        // so viewport handling matches what the page is told it is rendering for.
        let wantsDesktop = assumeMainActor { self.viewModel?.isDesktopMode(tabID: currentTabID) ?? false }
        preferences.preferredContentMode = wantsDesktop ? .desktop : .recommended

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

        let currentHost = webView.url?.host
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if adBlockFilter.shouldBlockNavigationURL(url, currentHost: currentHost, isMainFrame: isMainFrame) {
            Task { @MainActor in
                self.viewModel?.recordBlockedItems(tabID: currentTabID, count: 1)
            }
            decisionHandler(.cancel, preferences)
            return
        }

        if navigationAction.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }

        if navigationAction.targetFrame == nil {
            Task { @MainActor in
                self.viewModel?.openLinkInNewTab(url: url, inheritIncognitoFrom: currentTabID)
            }
            decisionHandler(.cancel, preferences)
            return
        }

        decisionHandler(.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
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

        if let http = navigationResponse.response as? HTTPURLResponse,
           navigationResponse.isForMainFrame,
           http.statusCode == 403,
           BrowserIdentity.looksLikeEmbeddedSignInRejection(http.url) {
            // The identity provider refuses this embedded sign-in. Do not leave a dead page: explain and
            // offer the system browser. NOTE: a session started there is not shared with NOVA.
            let rejectedURL = http.url
            Task { @MainActor in
                self.viewModel?.offerSystemBrowserSignIn(for: rejectedURL)
            }
            decisionHandler(.cancel)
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
            self.viewModel?.handleStartedWKDownload(download, url: url, webView: webView)
            self.viewModel?.closeTabIfItOnlyExistedForDownload(tabID: currentTabID)
        }
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        let url = navigationResponse.response.url
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleStartedWKDownload(download, url: url, webView: webView)
            self.viewModel?.closeTabIfItOnlyExistedForDownload(tabID: currentTabID)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleDidStartNavigation(tabID: currentTabID)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentTabID = self.tabID
        let title = webView.title
        let url = webView.url
        Task { @MainActor in
            self.viewModel?.handleDidFinishNavigation(tabID: currentTabID, url: url, title: title)
        }
        scheduleBlankPageCheck(for: webView, delay: 3.5, final: false)
        scheduleBlankPageCheck(for: webView, delay: 9.0, final: true)
    }

    /// Detects pages that "finished" loading but show nothing (failed scripts, blocked resources, dead sessions).
    /// It never covers the page: it only raises a dismissible banner with recovery options, and clears itself
    /// if content shows up later (slow SPAs on the A8X).
    private func scheduleBlankPageCheck(for webView: WKWebView, delay: TimeInterval, final: Bool) {
        let currentTabID = self.tabID
        let expectedURL = webView.url
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak webView, weak self] in
            guard let webView = webView, let self = self else { return }
            guard webView.url == expectedURL, !webView.isLoading,
                  let url = webView.url, url.absoluteString != "about:blank" else { return }
            let js = """
            (function() {
                try {
                    if (document.contentType && document.contentType !== 'text/html') return -1;
                    var b = document.body;
                    if (!b) return 0;
                    var text = (b.innerText || '').trim().length;
                    var media = b.querySelectorAll('img,video,canvas,svg,iframe,object,embed,input,button').length;
                    return text + media;
                } catch (e) { return -1; }
            })();
            """
            webView.evaluateJavaScript(js) { result, _ in
                let count = (result as? NSNumber)?.intValue ?? -1
                Task { @MainActor in
                    if count == 0 {
                        self.viewModel?.setBlankPageSuspected(tabID: currentTabID, suspected: true)
                    } else if count > 0 {
                        self.viewModel?.setBlankPageSuspected(tabID: currentTabID, suspected: false)
                    }
                }
            }
            _ = final
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error, failingURL: webView.url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error, failingURL: webView.url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // WebKit killed the page's process (usually memory pressure on a 2 GB device). Recover in a controlled way:
        // reload from the real URL at most twice, then show an explicit error instead of looping.
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.handleWebContentProcessTerminated(tabID: currentTabID)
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
            }
            return nil
        }

        // Plain target="_blank" links do not need an opener: a regular new tab is enough (and cheaper).
        let isPlainLink = navigationAction.navigationType == .linkActivated
            && !BrowserIdentity.isAuthenticationHost(targetURL?.host)
            && !BrowserIdentity.isAuthenticationHost(sourceHost)
        if isPlainLink {
            if let url = targetURL, url.absoluteString != "about:blank" {
                Task { @MainActor in
                    self.viewModel?.openLinkInNewTab(url: url, inheritIncognitoFrom: currentTabID)
                }
            }
            return nil
        }

        // Script-opened windows (Google Identity / OAuth / payment popups) must keep `window.opener` and the
        // configuration WebKit gives us, otherwise the login finishes in a window nobody listens to and the
        // original page stays blank. WebKit already refuses window.open without a user gesture
        // (javaScriptCanOpenWindowsAutomatically = false), so reaching this point means the user asked for it.
        return assumeMainActor {
            self.viewModel?.openPopupTab(
                configuration: configuration,
                openerTabID: currentTabID,
                targetURL: targetURL
            )
        }
    }

    func webViewDidClose(_ webView: WKWebView) {
        let currentTabID = self.tabID
        Task { @MainActor in
            self.viewModel?.closeTab(currentTabID)
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        presentAlert(title: frame.request.url?.host ?? "NOVA Browser", message: message, style: .alert) {
            completionHandler()
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let presenter = topMostViewController() else {
            completionHandler(false)
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "Confirmar", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "Aceptar", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard let presenter = topMostViewController() else {
            completionHandler(nil)
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "Entrada", message: prompt, preferredStyle: .alert)
        alert.addTextField { textField in
            textField.text = defaultText
        }
        alert.addAction(UIAlertAction(title: "Cancelar", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "Aceptar", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }

    private func presentAlert(title: String, message: String, style: UIAlertController.Style, completion: @escaping () -> Void) {
        guard let presenter = topMostViewController() else {
            completion()
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: style)
        alert.addAction(UIAlertAction(title: "Aceptar", style: .default) { _ in completion() })
        presenter.present(alert, animated: true)
    }

    private func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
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

        if !runtime.hasLoadedInitialURL, let url = tab.currentURL {
            runtime.hasLoadedInitialURL = true
            var request = URLRequest(url: url)
            request.cachePolicy = .useProtocolCachePolicy
            runtime.webView.load(request)
        }
    }
}
