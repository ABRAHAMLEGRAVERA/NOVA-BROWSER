import Combine
import Foundation
import UIKit
import WebKit

@MainActor
final class TabSnapshotStore: ObservableObject {
    static let shared = TabSnapshotStore()

    @Published private(set) var revision: Int = 0

    private let memoryCache: NSCache<NSUUID, UIImage> = {
        let cache = NSCache<NSUUID, UIImage>()
        cache.countLimit = 16
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private let diskDirectory: URL
    private let diskQueue = DispatchQueue(label: "com.novabrowser.tabSnapshots", qos: .utility)

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.diskDirectory = caches.appendingPathComponent("NOVABrowser/TabThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    func image(for tabID: UUID, isIncognito: Bool = false) -> UIImage? {
        if let cached = memoryCache.object(forKey: tabID as NSUUID) {
            return cached
        }
        guard !isIncognito else { return nil }
        let fileURL = diskFileURL(for: tabID)
        if let data = try? Data(contentsOf: fileURL),
           let img = UIImage(data: data) {
            let cost = Int(img.size.width * img.size.height * img.scale * 4)
            memoryCache.setObject(img, forKey: tabID as NSUUID, cost: cost)
            return img
        }
        return nil
    }

    func capture(webView: WKWebView, tabID: UUID, isIncognito: Bool, completion: (() -> Void)? = nil) {
        guard webView.bounds.width > 40, webView.bounds.height > 40 else {
            completion?()
            return
        }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 360
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            Task { @MainActor in
                if let self = self, let image = image {
                    let cost = Int(image.size.width * image.size.height * image.scale * 4)
                    self.memoryCache.setObject(image, forKey: tabID as NSUUID, cost: cost)
                    self.revision &+= 1

                    if !isIncognito {
                        let dest = self.diskFileURL(for: tabID)
                        self.diskQueue.async {
                            if let jpeg = image.jpegData(compressionQuality: 0.55) {
                                try? jpeg.write(to: dest, options: .atomic)
                            }
                        }
                    }
                }
                completion?()
            }
        }
    }

    func remove(for tabID: UUID) {
        memoryCache.removeObject(forKey: tabID as NSUUID)
        let dest = diskFileURL(for: tabID)
        diskQueue.async {
            try? FileManager.default.removeItem(at: dest)
        }
        revision &+= 1
    }

    func removeAll() {
        memoryCache.removeAllObjects()
        let dir = diskDirectory
        diskQueue.async {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
        revision &+= 1
    }

    func prune(keeping validTabIDs: Set<UUID>) {
        let dir = diskDirectory
        diskQueue.async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for file in files {
                let stem = file.deletingPathExtension().lastPathComponent
                if let uuid = UUID(uuidString: stem), !validTabIDs.contains(uuid) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    nonisolated func totalDiskBytes() -> Int64 {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("NOVABrowser/TabThumbs", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey])
            return sum + Int64(vals?.fileSize ?? 0)
        }
    }

    private func diskFileURL(for tabID: UUID) -> URL {
        diskDirectory.appendingPathComponent("\(tabID.uuidString).jpg")
    }
}
