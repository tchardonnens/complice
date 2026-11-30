import ImageIO
import SwiftUI

#if canImport(UIKit)
import UIKit

/// An image as the platform draws it: UIImage on iPhone, NSImage on the Mac.
typealias PlatformImage = UIImage
#else
import AppKit

typealias PlatformImage = NSImage
#endif

/// The few things the iPhone and Mac apps do differently below the views, so `AppModel` reads the same on both.
@MainActor
enum Platform {
    /// Reduce Motion is on: animations become short crossfades.
    static var reduceMotion: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }

    /// Asks Apple for this device's push token; the app delegate hands it to the server.
    static func registerForRemoteNotifications() {
        #if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }
}

extension PlatformImage {
    /// A small copy of a photo for a tile, made off the main thread.
    static func thumbnail(_ data: Data, side: CGFloat) async -> PlatformImage? {
        #if canImport(UIKit)
        await UIImage(data: data)?.byPreparingThumbnail(ofSize: CGSize(width: side, height: side))
        #else
        let pixels = Int(side * 2) // Retina
        let image = await Task.detached(priority: .userInitiated) { decodeImage(data, maxPixels: pixels) }.value
        return image.map { NSImage(cgImage: $0, size: .zero) }
        #endif
    }

    /// The whole photo, decoded off the main thread so the first draw doesn't stall the viewer.
    static func decodedForDisplay(_ data: Data) async -> PlatformImage? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
        #else
        let image = await Task.detached(priority: .userInitiated) { decodeImage(data, maxPixels: nil) }.value
        return image.map { NSImage(cgImage: $0, size: .zero) }
        #endif
    }
}

#if !canImport(UIKit)
/// Decodes an image upright, now rather than at first draw; at most `maxPixels` on its longer side.
private func decodeImage(_ data: Data, maxPixels: Int?) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    var options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true, // apply EXIF orientation
        kCGImageSourceShouldCacheImmediately: true,
    ]
    if let maxPixels { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixels }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}
