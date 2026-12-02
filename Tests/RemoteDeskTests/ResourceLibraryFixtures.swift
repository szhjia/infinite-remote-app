import CryptoKit
import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

final class LibraryURLProtocol: URLProtocol, @unchecked Sendable {
    final class ResponseGate: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [@Sendable () -> Void]? = []

        func deliver(_ response: @escaping @Sendable () -> Void) {
            let held = lock.withLock {
                guard pending != nil else { return false }
                pending?.append(response)
                return true
            }
            if !held {
                response()
            }
        }

        func open() {
            let responses = lock.withLock {
                let responses = pending
                pending = nil
                return responses
            }
            responses?.forEach { $0() }
        }
    }

    struct Reply: Sendable {
        let status: Int
        let data: Data
        var gate: ResponseGate?
    }

    private nonisolated(unsafe) static var replies: [String: Reply] = [:]
    private nonisolated(unsafe) static var counts: [String: Int] = [:]
    private static let lock = NSLock()
    static func register(_ url: URL, _ reply: Reply) {
        lock.lock()
        defer { lock.unlock() }
        replies[url.absoluteString] = reply
    }

    static func requestCount(for url: URL) -> Int {
        lock.withLock { counts[url.absoluteString, default: 0] }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "fixtures.example" || request.url == ResourceLibrary.officialURL
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let url = request.url!
        Self.lock.lock()
        let reply = Self.replies[url.absoluteString]
        Self.counts[url.absoluteString, default: 0] += 1
        Self.lock.unlock()
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let deliver: @Sendable () -> Void = { [self, status = reply.status, data = reply.data] in
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(data.count)]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if let gate = reply.gate {
            gate.deliver(deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {}
}

@MainActor final class LibraryInputSource: RemoteInputSource {
    var onDevices: ([DeviceID]) -> Void = { _ in }
    var onMonitorState: (InputMonitorState) -> Void = { _ in }
    var onEvent: (DeviceID, RemoteInputEvent) -> Void = { _, _ in }
    var onAmbiguousDevices: (Set<DeviceID>) -> Void = { _ in }
    var selectedDevice: DeviceID?
    var state: InputMonitorState = .permission
    func refresh() -> InputMonitorState {
        state
    }
}

func librarySession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LibraryURLProtocol.self]
    return URLSession(configuration: configuration)
}

func resourceFixture() -> URL {
    Bundle.module.resourceURL!.appending(path: "Fixtures/Packages/xiaomi-2-pro")
}

func libraryArchive(_ directory: URL, from source: URL = resourceFixture()) throws -> Data {
    let archive = directory.appending(path: "fixture.zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.currentDirectoryURL = source.deletingLastPathComponent()
    process.arguments = ["-q", "-r", archive.path, source.lastPathComponent]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return try Data(contentsOf: archive)
}

func sourceCatalog(
    _ archive: Data,
    id: String = "xiaomi-2-pro",
    release: String? = nil,
    hash: String? = nil,
    package: String = "remote.zip"
) throws -> Data {
    let release = try release ?? RemoteDefinition.read(resourceFixture()).manifest.release
    return try JSONSerialization.data(withJSONObject: [
        "formatVersion": 2, "id": "test-source", "name": ["en": "Test source", "zh": "测试源"],
        "models": [["id": id, "release": release, "name": ["en": "Xiaomi Remote", "zh": "小米遥控器"],
                    "summary": ["en": "Test remote", "zh": "测试遥控器"], "package": package,
                    "packageSHA256": hash ?? SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()]]
    ])
}

func temporaryLibraryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func copyResourceFixture(
    to directory: URL,
    id: String = "xiaomi-2-pro",
    release: String = "1.0.0",
    vendor: Int = 10007,
    product: Int = 12984
) throws -> URL {
    let folder = directory.appending(path: UUID().uuidString)
    try FileManager.default.copyItem(at: resourceFixture(), to: folder)
    let manifestURL = folder.appending(path: "manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    manifest["id"] = id
    manifest["release"] = release
    manifest["devices"] = [["vendor": vendor, "product": product]]
    try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
    return folder
}
