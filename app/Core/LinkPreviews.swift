import Foundation
import ImageIO
import LinkPresentation
import UniformTypeIdentifiers

/// Makes a message's link preview on the sender's phone. The partner's phone only draws what
/// arrives in the encrypted message, so the site never learns it was opened there.
enum LinkPreviews {
    /// The first web link in a message's text.
    static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.matches(in: text, range: range)
            .compactMap(\.url)
            .first { $0.scheme == "https" || $0.scheme == "http" }
    }

    /// A preview of the link, or nil when the page gives nothing worth showing. Gives up after a few
    /// seconds, so a slow site only costs the preview, never the message.
    static func make(for url: URL) async -> LinkPreview? {
        if let id = xPostID(url), let post = await xPost(id: id, url: url) { return post }
        return await openGraph(url)
    }

    // MARK: OpenGraph, through Apple's LinkPresentation

    @MainActor
    private static func openGraph(_ url: URL) async -> LinkPreview? {
        let provider = LPMetadataProvider()
        provider.timeout = 5
        guard let metadata = try? await provider.startFetchingMetadata(for: url) else { return nil }
        var image: Data?
        if let item = metadata.imageProvider {
            image = await jpeg(from: item)
        }
        let title = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title?.isEmpty == false || image != nil else { return nil }
        return LinkPreview(url: url.absoluteString, title: title, site: siteName(metadata.url ?? url), image: image)
    }

    private static func jpeg(from item: NSItemProvider) async -> Data? {
        let data: Data? = await withCheckedContinuation { done in
            _ = item.loadDataRepresentation(for: .image) { data, _ in done.resume(returning: data) }
        }
        return data.flatMap(smallJPEG)
    }

    /// "youtube.com" for www.youtube.com.
    private static func siteName(_ url: URL) -> String? {
        guard let host = url.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: X posts

    /// X answers anonymous page fetches with an empty page, so a post's preview comes from the
    /// endpoint X's own embedded posts read instead.
    static func xPostID(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased(),
              ["x.com", "twitter.com", "www.x.com", "www.twitter.com", "mobile.twitter.com", "mobile.x.com"].contains(host) else { return nil }
        let parts = url.pathComponents // ["/", "nasa", "status", "123"]
        guard let i = parts.firstIndex(of: "status"), i + 1 < parts.count,
              parts[i + 1].allSatisfy(\.isNumber) else { return nil }
        return parts[i + 1]
    }

    private struct Tweet: Decodable {
        struct User: Decodable { let name: String; let screen_name: String }
        struct MediaItem: Decodable { let media_url_https: String? }
        let text: String
        let user: User
        let mediaDetails: [MediaItem]?
        let photos: [Photo]?
        struct Photo: Decodable { let url: String }
    }

    private static func xPost(id: String, url: URL) async -> LinkPreview? {
        var request = URLRequest(url: URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(id)&token=x&lang=en")!)
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let tweet = try? JSONDecoder().decode(Tweet.self, from: data) else { return nil }
        var image: Data?
        let picture = tweet.mediaDetails?.first?.media_url_https ?? tweet.photos?.first?.url
        if let picture, let pictureURL = URL(string: picture),
           let (bytes, _) = try? await URLSession.shared.data(from: pictureURL) {
            image = smallJPEG(bytes)
        }
        return LinkPreview(url: url.absoluteString, title: tweet.user.name, text: withoutTrailingLink(tweet.text),
                           site: "@\(tweet.user.screen_name) on X", image: image)
    }

    /// A post's text ends with a t.co link to its own picture; the card shows the picture instead.
    private static func withoutTrailingLink(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*https://t\.co/\w+$"#, with: "", options: .regularExpression)
    }

    // MARK: Picture

    /// The picture's budget. The server takes an encrypted message of at most 64 KB, and the
    /// picture is base64-encoded twice on the way (in the message, then as ciphertext), so 20 KB
    /// here leaves room for the text.
    static let imageBudget = 20_000

    /// A JPEG of the picture within `imageBudget`, smaller and softer until it fits; nil if it can't.
    static func smallJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        for (side, quality) in [(600, 0.6), (480, 0.55), (360, 0.5), (280, 0.45)] {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ] as CFDictionary) else { return nil }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(dest), out.length <= imageBudget { return out as Data }
        }
        return nil
    }
}
