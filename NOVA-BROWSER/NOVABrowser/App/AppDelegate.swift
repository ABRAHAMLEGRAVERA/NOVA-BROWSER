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
    private static var backgroundSessionCompletionHandlers: [String: () -> Void] = [:]

    static func registerBackgroundCompletionHandler(_ handler: @escaping () -> Void, forIdentifier identifier: String) {
        backgroundSessionCompletionHandlers[identifier] = handler
    }

    static func consumeBackgroundCompletionHandler(forIdentifier identifier: String) -> (() -> Void)? {
        backgroundSessionCompletionHandlers.removeValue(forKey: identifier)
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

        // Declare playback category lazily without activating at launch so background audio in other apps is untouched
        Task { @MainActor in
            AudioSessionController.configureCategoryIfNeeded()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        AppDelegate.registerBackgroundCompletionHandler(completionHandler, forIdentifier: identifier)
    }
}
