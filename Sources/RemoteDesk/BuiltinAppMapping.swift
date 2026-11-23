import Foundation
import OSLog
import RemoteCore

struct BuiltinAppMapping: Sendable {
    static let youkuBundleID = "com.youku.mac"

    /// The Youku client can crash during accessibility navigation. Keep its preset in development builds.
    static func isEnabled(for bundleID: String) -> Bool {
        #if DEBUG
            true
        #else
            bundleID != youkuBundleID
        #endif
    }

    let target: AppTarget
    let actions: [String: AgentAction]
    let browsing: [String: AgentAction]
    let pages: [Page]

    struct Page: Decodable, Sendable {
        let host: String
        let path: String
        let pathPrefix: String?
        let playback: Bool?
        let matchAnyPath: Bool?
        let fragmentPrefix: String?
        let windowTitle: String?
        let titlePrefix: String?
        let actions: [String: AgentAction]
        let videoLinkHost: String?
        let videoLinkPathPrefix: String?
        let videoLinkNamePattern: String?
        let videoLinkExcludePattern: String?
        let episodeLinkNamePattern: String?

        func matches(_ url: URL) -> Bool {
            guard url.host?.lowercased() == host else { return false }
            guard matchAnyPath == true else {
                if let pathPrefix {
                    guard url.path.hasPrefix(pathPrefix) else { return false }
                } else if !(url.path == path || (path == "/" && url.path.isEmpty)) {
                    return false
                }
                if let fragmentPrefix, url.fragment?.hasPrefix(fragmentPrefix) != true {
                    return false
                }
                return true
            }
            if let fragmentPrefix, url.fragment?.hasPrefix(fragmentPrefix) != true {
                return false
            }
            return true
        }

        func matchesWindowTitle(_ title: String) -> Bool {
            if let titlePrefix {
                return title.hasPrefix(titlePrefix)
            }
            return windowTitle == title
        }

        func isVideoLink(_ url: URL) -> Bool {
            guard let videoLinkHost, let videoLinkPathPrefix,
                  ["https", "http", "client"].contains(url.scheme?.lowercased() ?? "") else { return false }
            let normalizedHost = url.host?.lowercased()
            return (normalizedHost == videoLinkHost || normalizedHost == "www." + videoLinkHost)
                && url.path.hasPrefix(videoLinkPathPrefix)
        }

        /// Whether this page offers content browsing, either through link URLs or link names.
        var browsesContent: Bool {
            videoLinkHost != nil || videoLinkNamePattern != nil
        }

        func controls(_ slot: String) -> Bool {
            if actions[slot] != nil {
                return true
            }
            guard browsesContent, let delimiter = slot.firstIndex(of: "-") else { return false }
            return actions[String(slot[..<delimiter])] != nil
        }
    }

    private struct Document: Decodable {
        let actions: [String: AgentAction]
        let browsing: [String: AgentAction]?
        let pages: [Page]?
    }

    private static let log = Logger(subsystem: "com.xahacktech.infinite-remote", category: "AppMappings")

    static let all: [Self] = {
        guard let directory = Bundle.module.url(forResource: "AppMappings", withExtension: nil) else {
            log.error("Bundled app mappings are missing")
            return []
        }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            return files.filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .compactMap { file in
                    let bundleID = file.deletingPathExtension().lastPathComponent
                    guard isEnabled(for: bundleID) else { return nil }
                    do {
                        let data = try Data(contentsOf: file)
                        let decoder = JSONDecoder()
                        let target = AppTarget(bundleID: bundleID)
                        if let document = try? decoder.decode(Document.self, from: data) {
                            return Self(
                                target: target,
                                actions: document.actions,
                                browsing: document.browsing ?? [:],
                                pages: document.pages ?? []
                            )
                        }
                        return try Self(
                            target: target,
                            actions: decoder.decode([String: AgentAction].self, from: data),
                            browsing: [:],
                            pages: []
                        )
                    } catch {
                        let filename = file.lastPathComponent
                        let reason = String(describing: error)
                        log
                            .error(
                                "Could not read app mapping \(filename, privacy: .public): \(reason, privacy: .public)"
                            )
                        return nil
                    }
                }
        } catch {
            log.error("Could not list bundled app mappings: \(String(describing: error), privacy: .public)")
            return []
        }
    }()
}
