import CryptoKit
import Foundation
import RemoteCore
@testable import RemoteDesk
import Testing

final class LibraryURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        let status: Int
        let data: Data
    }

    private nonisolated(unsafe) static var replies: [String: Reply] = [:]
    private static let lock = NSLock()
    static func register(_ url: URL, _ reply: Reply) {
        lock.lock()
        defer { lock.unlock() }
        replies[url.absoluteString] = reply
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "fixtures.example"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.lock.lock()
        let reply = Self.replies[request.url!.absoluteString]
        Self.lock.unlock()
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": String(reply.data.count)]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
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

func libraryArchive(_ directory: URL) throws -> Data {
    let archive = directory.appending(path: "fixture.zip")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.currentDirectoryURL = resourceFixture().deletingLastPathComponent()
    process.arguments = ["-q", "-r", archive.path, "xiaomi-2-pro"]
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return try Data(contentsOf: archive)
}

func sourceCatalog(
    _ archive: Data,
    id: String = "xiaomi-2-pro",
    release: String? = nil,
    hash: String? = nil
) throws -> Data {
    let release = try release ?? RemoteDefinition.read(resourceFixture()).manifest.release
    return try JSONSerialization.data(withJSONObject: [
        "formatVersion": 2, "id": "test-source", "name": ["en": "Test source", "zh": "测试源"],
        "models": [["id": id, "release": release, "name": ["en": "Xiaomi Remote", "zh": "小米遥控器"],
                    "summary": ["en": "Test remote", "zh": "测试遥控器"], "package": "remote.zip",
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
