import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Where chat GIFs come from (1.2): GIPHY, or drawn on the phone for the mocks.
protocol GIFLibrary: AnyObject {
    /// Whether people can look for a GIF to send. Without an API key they can still see ones sent.
    var canSearch: Bool { get }
    /// A page of GIFs for `query`, or the trending ones when it's blank.
    func search(_ query: String, offset: Int) async throws -> [ChatGIF]
    /// The GIF file.
    func data(for id: String) async throws -> Data
}

extension EnvironmentValues {
    @Entry var gifLibrary: (any GIFLibrary)?
}

/// GIPHY's REST API: no SDK, no cookies and no identifiers. GIPHY sees the search terms and the
/// phone's address, and nothing about who's asking.
final class GIPHYLibrary: GIFLibrary {
    nonisolated static let pageSize = 24
    /// A 200-point-wide GIF is far smaller; anything bigger isn't one.
    private static let maxBytes = 8 * 1024 * 1024

    private let apiKey: String?
    private let session: URLSession
    private let cache = NSCache<NSString, NSData>()

    init(apiKey: String? = GIPHYLibrary.bundledKey, configuration: URLSessionConfiguration = .default) {
        self.apiKey = apiKey
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 64 << 20, directory: nil)
        session = URLSession(configuration: configuration)
        cache.totalCostLimit = 24 << 20
    }

    /// `GIPHY_API_KEY` from `Config.xcconfig`; nil for the template's placeholder.
    static var bundledKey: String? {
        usable(Bundle.main.object(forInfoDictionaryKey: "GiphyAPIKey") as? String)
    }

    nonisolated static func usable(_ key: String?) -> String? {
        guard let key, !key.isEmpty, !key.contains("YOUR-"), !key.contains("$(") else { return nil }
        return key
    }

    var canSearch: Bool { apiKey != nil }

    func search(_ query: String, offset: Int) async throws -> [ChatGIF] {
        guard let apiKey, let url = Self.searchURL(query, offset: offset, key: apiKey, language: LanguageSettings.shared.language) else {
            throw DomainError.gifsDisabled
        }
        return try Self.gifs(in: try await load(url))
    }

    func data(for id: String) async throws -> Data {
        guard let url = Self.mediaURL(id) else { throw DomainError.invalidInput }
        if let held = cache.object(forKey: id as NSString) { return held as Data }
        let data = try await load(url)
        guard data.count <= Self.maxBytes else { throw DomainError.invalidInput }
        cache.setObject(data as NSData, forKey: id as NSString, cost: data.count)
        return data
    }

    private func load(_ url: URL) async throws -> Data {
        do {
            let (data, response) = try await session.data(from: url)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200..<300: return data
            case 429: throw DomainError.tooManyAttempts
            case let code: throw DomainError.unknown("giphy_\(code)")
            }
        } catch let error as DomainError {
            throw error
        } catch {
            if OperationCancellation.isCancellation(error) { throw CancellationError() }
            throw DomainError.offline
        }
    }

    nonisolated static func searchURL(_ query: String, offset: Int, key: String, language: String) -> URL? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var components = URLComponents(string: "https://api.giphy.com/v1/gifs/\(query.isEmpty ? "trending" : "search")")
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: key),
            URLQueryItem(name: "limit", value: String(pageSize)),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "rating", value: "pg"),
            URLQueryItem(name: "bundle", value: "messaging_non_clips"),
        ]
        if !query.isEmpty {
            components?.queryItems? += [URLQueryItem(name: "q", value: String(query.prefix(50))), URLQueryItem(name: "lang", value: language)]
        }
        return components?.url
    }

    /// Built here, never taken from a message, so a message can't point the app at another site.
    nonisolated static func mediaURL(_ id: String) -> URL? {
        guard ChatGIF.isValid(id: id) else { return nil }
        return URL(string: "https://media.giphy.com/media/\(id)/200w.gif")
    }

    nonisolated static func gifs(in data: Data) throws -> [ChatGIF] {
        struct Response: Decodable {
            struct Item: Decodable {
                struct Images: Decodable {
                    struct Size: Decodable { let width: String; let height: String }
                    let fixed_width: Size?
                }
                let id: String
                let title: String?
                let images: Images?
            }
            let data: [Item]
        }
        let items = try JSONDecoder().decode(Response.self, from: data).data
        var seen: Set<String> = []
        return items.compactMap { item in
            guard ChatGIF.isValid(id: item.id), let size = item.images?.fixed_width,
                  let width = Int(size.width), let height = Int(size.height),
                  (1...9999).contains(width), (1...9999).contains(height), seen.insert(item.id).inserted else { return nil }
            return ChatGIF(id: item.id, width: width, height: height, title: title(item.title ?? ""))
        }
    }

    /// "Happy Dance GIF by Studio" → "Happy Dance".
    nonisolated static func title(_ raw: String) -> String {
        let end = raw.range(of: #"\s*\b(GIF|Sticker)\b.*$"#, options: [.regularExpression, .caseInsensitive])
        return String(end.map { raw[..<$0.lowerBound] } ?? raw[...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

#if DEBUG
/// GIFs drawn on the phone, so the picker and chats work on the mocks without a network or key.
final class MockGIFLibrary: GIFLibrary {
    let canSearch = true
    /// Thrown by the next search.
    var nextError: DomainError?

    private static let names = ["bounce", "wave", "party", "goal", "high five", "nice", "let's go", "gg"]

    func search(_ query: String, offset: Int) async throws -> [ChatGIF] {
        if let error = nextError {
            nextError = nil
            throw error
        }
        guard offset == 0 else { return [] }
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        return Self.names.enumerated().filter { query.isEmpty || $0.element.contains(query) }.map { index, name in
            ChatGIF(id: "mock\(name.filter(\.isLetter))", width: 200, height: 120 + index * 37 % 120, title: name.capitalized)
        }
    }

    func data(for id: String) async throws -> Data {
        let hue = CGFloat(id.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }) / 360
        let size = CGSize(width: 200, height: 150)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let data = NSMutableData()
        let frames = 12
        guard let file = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil) else {
            throw DomainError.unknown("mock_gif")
        }
        CGImageDestinationSetProperties(file, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for frame in 0..<frames {
            let image = renderer.image { context in
                UIColor(hue: hue, saturation: 0.35, brightness: 0.95, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                let height = abs(sin(Double(frame) / Double(frames) * .pi)) * 80
                UIColor(hue: hue, saturation: 0.8, brightness: 0.6, alpha: 1).setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 80, y: 100 - height, width: 40, height: 40))
            }
            if let image = image.cgImage {
                CGImageDestinationAddImage(file, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.07]] as CFDictionary)
            }
        }
        CGImageDestinationFinalize(file)
        return data as Data
    }
}
#endif
