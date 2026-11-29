import Combine
import UIKit
import WebKit

/// Small page thumbnails for the tab switcher.
///
/// Designed for a 2 GB device: thumbnails are rendered at a low fixed width, held in a tiny `NSCache`
/// (auto-evicted under pressure) and mirrored to disk as ~15-25 KB JPEGs. Private tabs are memory-only
/// and never written to disk.
@MainActor
final class TabSnapshotStore: ObservableObject {
    static let shared = TabSnapshotStore()

    /// Bumped whenever a thumbnail changes so SwiftUI cards refresh.
    @Published private(set) var revision: Int = 0

    private let memory = NSCache<NSString, UIImage>()
    private let directory: URL
    private let diskQueue = DispatchQueue(label: "com.novabrowser.thumbs", qos: .utility)
    private static let snapshotWidth: CGFloat = 360

    private init() {
        memory.countLimit = 16
        memory.totalCostLimit = 8 * 1024 * 1024
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        directory = base.appendingPathComponent("NOVABrowser/TabThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(_ tabID: UUID) -> URL {
        directory.appendingPathComponent("\(tabID.uuidString).jpg")
    }

    func image(for tabID: UUID, isIncognito: Bool) -> UIImage? {
        let key = tabID.uuidString as NSString
        if let cached = memory.object(forKey: key) { return cached }
        guard !isIncognito,
              let data = try? Data(contentsOf: fileURL(tabID)),
              let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return image
    }

    func capture(webView: WKWebView, tabID: UUID, isIncognito: Bool, completion: (() -> Void)? = nil) {
        guard webView.bounds.width > 10, webView.bounds.height > 10 else {
            completion?()
            return
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(Self.snapshotWidth))
        config.afterScreenUpdates = false
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            Task { @MainActor in
                guard let self = self, let image = image else {
                    completion?()
                    return
                }
                self.memory.setObject(
                    image,
                    forKey: tabID.uuidString as NSString,
                    cost: Int(image.size.width * image.size.height * 4)
                )
                if !isIncognito, let data = image.jpegData(compressionQuality: 0.55) {
                    let url = self.fileURL(tabID)
                    self.diskQueue.async { try? data.write(to: url, options: .atomic) }
                }
                self.revision &+= 1
                completion?()
            }
        }
    }

    func remove(tabID: UUID) {
        memory.removeObject(forKey: tabID.uuidString as NSString)
        let url = fileURL(tabID)
        diskQueue.async { try? FileManager.default.removeItem(at: url) }
        revision &+= 1
    }

    func removeAll() {
        memory.removeAllObjects()
        let dir = directory
        diskQueue.async {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files { try? FileManager.default.removeItem(at: file) }
            }
        }
        revision &+= 1
    }

    func prune(keeping liveTabIDs: Set<UUID>) {
        let dir = directory
        diskQueue.async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for file in files {
                let name = file.deletingPathExtension().lastPathComponent
                if let id = UUID(uuidString: name), !liveTabIDs.contains(id) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }
}
