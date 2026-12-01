import AVFoundation
import UIKit

@MainActor
enum AudioSessionController {
    private static var isConfigured = false
    private static var isActive = false

    static func configureCategoryIfNeeded() {
        guard !isConfigured else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
            isConfigured = true
        } catch {
            // Keep resilient in restricted environments
        }
    }

    static func activatePlayback() {
        configureCategoryIfNeeded()
        guard !isActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            isActive = true
        } catch {
            // Keep resilient if system refuses audio activation
        }
    }

    static func deactivatePlayback() {
        guard isActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            isActive = false
        } catch {
            isActive = false
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    private static let handlerLock = NSLock()
    private static var backgroundSessionCompletionHandlers: [String: () -> Void] = [:]

    static func registerBackgroundCompletionHandler(_ handler: @escaping () -> Void, forIdentifier identifier: String) {
        handlerLock.lock()
        backgroundSessionCompletionHandlers[identifier] = handler
        handlerLock.unlock()
    }

    static func consumeBackgroundCompletionHandler(forIdentifier identifier: String) -> (() -> Void)? {
        handlerLock.lock()
        let handler = backgroundSessionCompletionHandlers.removeValue(forKey: identifier)
        handlerLock.unlock()
        return handler
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Bounded URLCache for URLSession (WKWebView manages its own internal WebKit cache)
        URLCache.shared = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024,
            diskPath: "nova_url_cache"
        )

        NovaDiagnosticsLogger.shared.start()

        // Probe real WebKit navigator.userAgent and configure playback category lazily without activating at launch
        Task { @MainActor in
            BrowserIdentity.probeSystemUserAgentIfNeeded()
            AudioSessionController.configureCategoryIfNeeded()
        }
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        NovaDiagnosticsLogger.shared.markCleanExit(reason: "applicationWillTerminate", liveWebViewCount: 0)
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        AppDelegate.registerBackgroundCompletionHandler(completionHandler, forIdentifier: identifier)
    }
}
