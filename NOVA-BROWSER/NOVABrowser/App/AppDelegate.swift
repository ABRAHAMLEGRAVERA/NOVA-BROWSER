import AVFoundation
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // URLCache.shared only serves NOVA's own URLSession traffic (translator, filter-list updates).
        // WKWebView keeps its own HTTP cache inside WebKit's network process, which apps cannot size, so a large
        // value here would only waste RAM/disk on a 2 GB device.
        URLCache.shared = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024,
            diskPath: "nova_url_cache"
        )

        // Declare the playback category (needed for background audio and Picture-in-Picture) but do NOT activate
        // the session at launch: activating it immediately interrupts music/podcasts playing in other apps.
        // It is activated when a page actually plays media (see AudioSessionController).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        return true
    }
}

enum AudioSessionController {
    private static var isActive = false

    /// Called when a page starts exposing/playing video so audio keeps working across app switches and PiP.
    static func activatePlayback() {
        guard !isActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            isActive = true
        } catch {
            // Non-fatal: playback still works in the foreground.
        }
    }

    /// Hand audio focus back to other apps once nothing is playing.
    static func deactivatePlayback() {
        guard isActive else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        isActive = false
    }
}
