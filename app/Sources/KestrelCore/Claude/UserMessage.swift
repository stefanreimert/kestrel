import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A message from the user to Claude: text plus images, sent as one user message (NOTES, "Afbeeldingen en bestanden
/// in een bericht").
public struct UserMessage: Sendable, Hashable, Codable {
    public var text: String
    public var images: [PromptImage]

    public init(text: String = "", images: [PromptImage] = []) {
        self.text = text
        self.images = images
    }

    /// Nothing to send: no images and only whitespace.
    public var isEmpty: Bool {
        images.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The same message with the text trimmed.
    public var trimmed: UserMessage {
        UserMessage(text: text.trimmingCharacters(in: .whitespacesAndNewlines), images: images)
    }

    /// One message from several, e.g. messages that waited in the queue: the texts one after the other, all images.
    public static func joined(_ messages: [UserMessage]) -> UserMessage {
        UserMessage(
            text: messages.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n"),
            images: messages.flatMap(\.images))
    }
}

/// An image in a message to Claude, in one of the formats the API takes (PNG, JPEG, GIF or WebP) and within its
/// limits. Make one with `prepare(_:name:)`, which converts and scales down what needs it (SPEC, Besluiten).
public struct PromptImage: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    /// `image/png`, `image/jpeg`, `image/gif` or `image/webp`.
    public var mediaType: String
    public var data: Data
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(id: UUID = UUID(), mediaType: String, data: Data, pixelWidth: Int = 0, pixelHeight: Int = 0) {
        self.id = id
        self.mediaType = mediaType
        self.data = data
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// The same image, whatever its `id` (which only tells the views apart, e.g. after reading it back from the queue).
    public static func == (a: PromptImage, b: PromptImage) -> Bool {
        a.mediaType == b.mediaType && a.data == b.data
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mediaType)
        hasher.combine(data)
    }

    /// The image of an `image` block with base64 data, e.g. from a transcript; nil when the data is missing or broken.
    public init?(block json: JSONValue) {
        guard json["type"]?.string == "image", let source = json["source"], source["type"]?.string == "base64",
              let base64 = source["data"]?.string, let data = Data(base64Encoded: base64) else { return nil }
        let mediaType = source["media_type"]?.string ?? "image/png"
        let size = Self.pixelSize(of: data)
        self.init(mediaType: mediaType, data: data, pixelWidth: size?.width ?? 0, pixelHeight: size?.height ?? 0)
    }

    // MARK: Limits

    /// Longest side Kestrel sends; the API scales down above ~1568 px anyway (NOTES).
    public static let maxPixelSize = 2000
    /// The API's limit per image.
    public static let maxBytes = 5 * 1024 * 1024
    /// Larger files are refused before reading them as an image.
    public static let maxSourceBytes = 30 * 1024 * 1024
    public static let maxPerMessage = 10

    /// Formats the API takes, by their type identifier.
    static let sendable: [String: String] = [
        UTType.png.identifier: "image/png",
        UTType.jpeg.identifier: "image/jpeg",
        UTType.gif.identifier: "image/gif",
        UTType.webP.identifier: "image/webp",
    ]

    /// Media type and file extension of `UTType`s Kestrel writes itself.
    static func fileExtension(for mediaType: String) -> String {
        switch mediaType {
        case "image/jpeg": "jpg"
        case "image/gif": "gif"
        case "image/webp": "webp"
        default: "png"
        }
    }

    public var fileExtension: String { Self.fileExtension(for: mediaType) }

    // MARK: Preparing

    /// Turns image data (a file or the clipboard) into an image Claude can take. PNG, JPEG, GIF and WebP within the
    /// limits stay as they are; anything else macOS can read (TIFF, HEIC, BMP, …) or anything larger is scaled down
    /// to `maxPixelSize` and becomes PNG, or JPEG for photos and when PNG is too large.
    /// - Parameter name: the file name for messages, if there is one.
    public static func prepare(_ data: Data, name: String? = nil) throws -> PromptImage {
        guard data.count <= maxSourceBytes else { throw PromptImageError.tooLarge(name: name, bytes: data.count) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw PromptImageError.notAnImage(name: name) }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1

        if let mediaType = sendable[type], max(width, height) <= maxPixelSize, data.count <= maxBytes, orientation == 1 {
            return PromptImage(mediaType: mediaType, data: data, pixelWidth: width, pixelHeight: height)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height)),
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PromptImageError.notAnImage(name: name)
        }
        let photo = type == UTType.jpeg.identifier || type == UTType.heic.identifier || type == UTType.heif.identifier
        var candidates: [(UTType, String)] = [(.png, "image/png"), (.jpeg, "image/jpeg")]
        if photo { candidates.reverse() }
        for (format, mediaType) in candidates {
            if let encoded = encode(image, as: format), encoded.count <= maxBytes {
                return PromptImage(mediaType: mediaType, data: encoded, pixelWidth: image.width, pixelHeight: image.height)
            }
        }
        throw PromptImageError.tooLarge(name: name, bytes: data.count)
    }

    /// Reads an image file and prepares it; refuses files that are too large before reading them.
    public static func prepare(contentsOf url: URL) throws -> PromptImage {
        let name = url.lastPathComponent
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxSourceBytes else { throw PromptImageError.tooLarge(name: name, bytes: size) }
        guard let data = try? Data(contentsOf: url) else { throw PromptImageError.notAnImage(name: name) }
        return try prepare(data, name: name)
    }

    /// Whether a file is an image by its type (extension), so dragging it attaches it instead of inserting its path.
    public static func isImageFile(_ url: URL) -> Bool {
        guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .svg)
    }

    /// A small version for a thumbnail.
    public func thumbnail(maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The `image` block of a user message.
    func block(includeData: Bool) -> JSONValue {
        let data: JSONValue = includeData ? .string(data.base64EncodedString()) : .string("<\(data.count) bytes>")
        return ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType), "data": data]]
    }

    /// "2 afbeeldingen"; nil for none.
    static func count(_ images: Int) -> String? {
        images == 0 ? nil : images == 1 ? localized("1 afbeelding") : localized("\(images) afbeeldingen")
    }

    /// An event of the CLI with only the size of the images in it, for the logs. MCP and the CLI each have their own
    /// form: `data` beside a type, or inside `source`.
    static func withoutData(_ json: JSONValue) -> JSONValue {
        switch json {
        case .array(let items):
            return .array(items.map(withoutData))
        case .object(var object):
            if let data = object["data"]?.string, object["media_type"] != nil || object["mimeType"] != nil {
                object["data"] = .string("<\(data.utf8.count / 4 * 3) bytes>")
            }
            return .object(object.mapValues(withoutData))
        default:
            return json
        }
    }

    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        let properties: [CFString: Any] = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.85] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

public enum PromptImageError: Error, Equatable, LocalizedError {
    case notAnImage(name: String?)
    case tooLarge(name: String?, bytes: Int)
    case tooMany

    public var errorDescription: String? {
        switch self {
        case .notAnImage(let name?):
            return localized("‘\(name)’ is geen afbeelding die Kestrel kan lezen.")
        case .notAnImage(nil):
            return localized("Het klembord bevat geen afbeelding die Kestrel kan lezen.")
        case .tooLarge(let name, let bytes):
            let megabytes = Int((Double(bytes) / 1_048_576).rounded(.up))
            let limit = PromptImage.maxSourceBytes / 1_048_576
            if let name {
                return localized("‘\(name)’ is te groot (\(megabytes) MB); het maximum is \(limit) MB.")
            }
            return localized("De afbeelding is te groot (\(megabytes) MB); het maximum is \(limit) MB.")
        case .tooMany:
            return localized("Hooguit \(PromptImage.maxPerMessage) afbeeldingen per bericht.")
        }
    }
}

/// Paths of dragged files in the text of a prompt, the way the Claude Code terminal puts them there (NOTES).
public enum PromptPaths {
    /// Each path between single quotes (double quotes when the path has one), separated by spaces.
    public static func quoted(_ urls: [URL]) -> String {
        urls.map { url in
            let path = url.path
            return path.contains("'") ? "\"\(path)\"" : "'\(path)'"
        }.joined(separator: " ")
    }
}
