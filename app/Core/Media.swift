import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// Stickers and GIFs on this device: the bytes of those in the conversation, and my own stickers.
/// Both live in the App Group, beside the conversation, and are shared by the iPhone and Mac code.
enum MediaFiles {
    static var folder: URL {
        SecureChannel.stateURL.deletingLastPathComponent()
    }

    /// Decrypted stickers and GIFs of the conversation, by media id, so they show at once after a
    /// relaunch. They go when their message vanishes (`keep`).
    static var cache: URL { folder.appending(path: "media", directoryHint: .isDirectory) }

    static func cached(_ id: String) -> Data? {
        try? Data(contentsOf: cache.appending(path: id))
    }

    static func store(_ data: Data, as id: String) {
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try? data.write(to: cache.appending(path: id), options: .atomic)
    }

    /// Deletes every cached file whose message is gone.
    static func keep(_ ids: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: cache.path(percentEncoded: false)) else { return }
        for file in files where !ids.contains(file) {
            try? FileManager.default.removeItem(at: cache.appending(path: file))
        }
    }
}

/// My stickers: made from my photos, or saved from the conversation. Newest first.
struct Sticker: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var width: Double
    var height: Double
}

enum StickerLibrary {
    private static var folder: URL { MediaFiles.folder.appending(path: "stickers", directoryHint: .isDirectory) }
    private static var index: URL { folder.appending(path: "stickers.json") }

    static func load() -> [Sticker] {
        (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([Sticker].self, from: $0) } ?? []
    }

    static func data(_ sticker: Sticker) -> Data? {
        try? Data(contentsOf: folder.appending(path: sticker.id + ".png"))
    }

    /// Adds a sticker (PNG with transparency) in front; returns the library as it now is.
    static func add(_ png: Data, width: Double, height: Double) throws -> [Sticker] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sticker = Sticker(width: width, height: height)
        try png.write(to: folder.appending(path: sticker.id + ".png"), options: .atomic)
        return try save([sticker] + load())
    }

    static func remove(_ sticker: Sticker) throws -> [Sticker] {
        try? FileManager.default.removeItem(at: folder.appending(path: sticker.id + ".png"))
        return try save(load().filter { $0.id != sticker.id })
    }

    private static func save(_ stickers: [Sticker]) throws -> [Sticker] {
        try JSONEncoder().encode(stickers).write(to: index, options: .atomic)
        return stickers
    }
}

/// A sticker from a photo, as in Messages: the subject lifted off its background (Vision), with a
/// white edge round it, at most 512 px, as a PNG. A photo where Vision finds no subject (or a
/// device without the Neural Engine, such as the simulator) becomes a rounded square of the photo.
enum StickerMaker {
    struct Made {
        let png: Data
        let width: Double
        let height: Double
    }

    static func make(from data: Data) async -> Made? {
        await Task.detached(priority: .userInitiated) { render(data) }.value
    }

    private static func render(_ data: Data) -> Made? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1024,
              ] as CFDictionary)
        else { return nil }
        let image = CIImage(cgImage: photo)
        let shape = lifted(photo) ?? rounded(image)
        // The white edge: the shape's silhouette, widened, under it.
        let edge = max(shape.extent.width, shape.extent.height) * 0.03
        let silhouette = shape.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0),
        ])
        .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: edge])
        let outlined = shape.composited(over: silhouette)
        let bounds = outlined.extent.insetBy(dx: -2, dy: -2).integral
        let scale = min(1, 512 / max(bounds.width, bounds.height))
        let final = outlined.cropped(to: bounds)
            .transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cg = context.createCGImage(final, from: CGRect(origin: .zero, size: CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded()))) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return Made(png: out as Data, width: Double(cg.width), height: Double(cg.height))
    }

    /// The photo's subjects, cut out and cropped to them; nil when there are none.
    private static func lifted(_ photo: CGImage) -> CIImage? {
        guard #available(iOS 17, macOS 14, *) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: photo)
        guard (try? handler.perform([request])) != nil,
              let result = request.results?.first, !result.allInstances.isEmpty,
              let buffer = try? result.generateMaskedImage(ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: true)
        else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        // Room for the edge all round.
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }

    /// The middle square of the photo with round corners.
    private static func rounded(_ image: CIImage) -> CIImage {
        let side = min(image.extent.width, image.extent.height)
        let square = CGRect(x: image.extent.midX - side / 2, y: image.extent.midY - side / 2, width: side, height: side)
        let cropped = image.cropped(to: square).transformed(by: CGAffineTransform(translationX: -square.minX, y: -square.minY))
        let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
            "inputExtent": CIVector(cgRect: CGRect(x: 0, y: 0, width: side, height: side)),
            "inputRadius": side * 0.18, "inputColor": CIColor.white,
        ])?.outputImage ?? CIImage(color: .white).cropped(to: cropped.extent)
        return cropped.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask,
        ])
    }
}

/// Whether the data is an image with more than one frame: a GIF (or animated PNG, WebP…).
func isAnimatedImage(_ data: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
    return CGImageSourceGetCount(source) > 1
}

/// The pixel size of an image's first frame, upright.
func imageSize(_ data: Data) -> CGSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double
    else { return nil }
    let orientation = props[kCGImagePropertyOrientation] as? UInt32 ?? 1
    return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
}

/// A sticker or GIF, animated if it has frames, on iPhone and Mac. Frames are decoded by ImageIO as
/// they play and stop when the view goes off screen, so a long conversation of GIFs stays light.
/// Reduce Motion shows the first frame only.
struct AnimatedImage: View {
    let data: Data
    @State private var frame: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let frame {
                Image(decorative: frame, scale: 1).resizable().interpolation(.medium)
            } else {
                Color.clear
            }
        }
        .task(id: TaskKey(data: data, still: reduceMotion)) { await play(still: reduceMotion) }
    }

    private struct TaskKey: Equatable {
        let data: Data
        let still: Bool
    }

    private func play(still: Bool) async {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        if still || CGImageSourceGetCount(source) < 2 {
            frame = await Task.detached { CGImageSourceCreateImageAtIndex(source, 0, nil) }.value
            return
        }
        let stop = StopFlag()
        await withTaskCancellationHandler {
            // ImageIO calls the block on the main queue, once per frame, until told to halt.
            let status = CGAnimateImageDataWithBlock(data as CFData, nil) { _, image, halt in
                if stop.isSet {
                    halt.pointee = true
                    return
                }
                MainActor.assumeIsolated { frame = image }
            }
            guard status == noErr else { return }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        } onCancel: {
            stop.set()
        }
    }

    /// Tells ImageIO's animation to stop when the view's task is cancelled. ImageIO calls the block
    /// on the main queue, once per frame.
    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false

        var isSet: Bool { lock.withLock { stopped } }
        func set() { lock.withLock { stopped = true } }
    }
}
