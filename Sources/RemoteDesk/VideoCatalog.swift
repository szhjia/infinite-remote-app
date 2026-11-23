import Foundation

/// Pure name-based semantics shared by video-app browse and episode navigation.
/// Chromium already exposes rich accessible names for cards and episodes; matching
/// those names survives layout churn that breaks DOM-shape and coordinate heuristics.
enum CardCatalog {
    /// Whether a link's accessible name looks like a content card, e.g. "独播 剧・30集全 嫁金钗".
    static func isCard(name: String, include: String, exclude: String?) -> Bool {
        let range = NSRange(name.startIndex..., in: name)
        guard let includePattern = try? NSRegularExpression(pattern: include),
              includePattern.firstMatch(in: name, range: range) != nil else { return false }
        if let exclude,
           let excludePattern = try? NSRegularExpression(pattern: exclude),
           excludePattern.firstMatch(in: name, range: range) != nil {
            return false
        }
        return true
    }

    /// Carousel clones re-expose the same card; the full name plus URL is a stable identity.
    static func dedupKey(name: String, url: URL?) -> String {
        url.map { "\(name)|\($0.absoluteString)" } ?? name
    }
}

/// Extracts episode numbers from window titles and link names, e.g. "谷雨 第12集 01-电视剧…".
enum EpisodePicker {
    static func episodeNumber(in text: String, pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }
}
