import Foundation
import XCTest
@testable import OfflineEngineKit

/// Answers every request with one fixed HTTP status and an empty body.
private actor StatusTransport: ModelDownloadTransport {
    let root: URL
    let statusCode: Int
    var requests = 0
    init(root: URL, statusCode: Int) { self.root = root; self.statusCode = statusCode }
    func fetch(_ request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        requests += 1
        let file = root.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        return (file, HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: [:])!)
    }
}

final class DownloadRetryPolicyTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private var asset: ModelAsset {
        ModelAsset(path: "model.gguf", url: URL(string: "https://huggingface.co/test/model")!,
                   sha256: String(repeating: "a", count: 64), bytes: 10)
    }

    private func requestCount(forStatus status: Int) async throws -> Int {
        let root = try directory()
        let transport = StatusTransport(root: root, statusCode: status)
        do {
            try await ResumableModelDownloader(transport: transport, chunkBytes: 4, retryDelayNanoseconds: 0)
                .download(asset, to: root.appendingPathComponent("model.partial")) { _ in }
            XCTFail("HTTP \(status) must fail the download")
        } catch {}
        return await transport.requests
    }

    func testForbiddenAndNotFoundAreNotRetried() async throws {
        let forbidden = try await requestCount(forStatus: 403)
        let notFound = try await requestCount(forStatus: 404)
        XCTAssertEqual(forbidden, 1)
        XCTAssertEqual(notFound, 1)
    }

    func testServerErrorsAndRateLimitsAreRetried() async throws {
        let unavailable = try await requestCount(forStatus: 503)
        let limited = try await requestCount(forStatus: 429)
        XCTAssertEqual(unavailable, 3)
        XCTAssertEqual(limited, 3)
    }

    func testPermanentStatusClassification() {
        for code in [400, 401, 403, 404, 410] { XCTAssertTrue(ResumableModelDownloader.isPermanentFailure(statusCode: code), "\(code)") }
        for code in [200, 206, 408, 425, 429, 500, 503] { XCTAssertFalse(ResumableModelDownloader.isPermanentFailure(statusCode: code), "\(code)") }
    }
}
