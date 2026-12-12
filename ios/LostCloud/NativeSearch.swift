import Foundation
import JavaScriptCore

/// Runs the same bundled search function as the browser. The context and its
/// cached catalog stay on a serial queue and never execute script from a server.
enum NativeSearch {
    private static let queue = DispatchQueue(label: "LostCloud.Search", qos: .userInitiated)
    private static let engine = Engine()

    static func filter(_ tracks: [Track], query: String) -> [Track] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !tracks.isEmpty else { return tracks }
        return queue.sync {
            guard !Task.isCancelled else { return [] }
            return engine.search(tracks, term: term) ?? tracks.filter {
                ("\($0.title) \($0.artist)").localizedStandardContains(term)
            }
        }
    }

    private final class Engine {
        private lazy var context: JSContext? = {
            guard let url = Bundle.main.url(forResource: "BrowserSearch", withExtension: "js"),
                  let script = try? String(contentsOf: url, encoding: .utf8),
                  let context = JSContext() else { return nil }
            context.evaluateScript(script, withSourceURL: url)
            return context.exception == nil ? context : nil
        }()

        private struct Document: Equatable {
            let title: String
            let artist: String
        }

        private var catalog: [Document] = []
        private var matcher: JSValue?

        func search(_ tracks: [Track], term: String) -> [Track]? {
            guard let context else { return nil }
            let documents = tracks.map { Document(title: $0.title, artist: $0.artist) }
            context.exception = nil
            if matcher == nil || catalog != documents {
                let input: [[String: Any]] = documents.enumerated().map { index, document in
                    ["id": index, "title": document.title, "artist": document.artist]
                }
                matcher = context.objectForKeyedSubscript("LostCloudSearch")?
                    .invokeMethod("makeSearch", withArguments: [input])
                guard context.exception == nil, matcher?.isObject == true else {
                    matcher = nil
                    return nil
                }
                catalog = documents
            }
            guard let result = matcher?.call(withArguments: [term]),
                  context.exception == nil, result.isArray,
                  let hits = result.toArray() as? [[String: Any]] else { return nil }
            return hits.compactMap { hit in
                guard let index = hit["id"] as? Int, tracks.indices.contains(index) else { return nil }
                return tracks[index]
            }
        }
    }
}
