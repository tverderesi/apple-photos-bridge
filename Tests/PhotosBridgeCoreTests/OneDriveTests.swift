import Foundation
import XCTest
@testable import PhotosBridgeCore

#if canImport(CryptoKit)
final class OneDriveTests: XCTestCase {
    private let key = String(repeating: "a", count: 64)

    func testCreatesOnlyInAppFolderAndDoesNotForwardBearer() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let staged = try await LocalOriginalSpool.stage(key: key, in: parent) {
            try Data("abc".utf8).write(to: $0)
        }
        let input = parent.appendingPathComponent(staged.directoryName).appendingPathComponent("original")
        var sent: [URLRequest] = []
        let graph = OneDriveAppFolder { request in
            sent.append(request)
            let response: Any
            let code: Int
            switch sent.count {
            case 1: response = ["id": "example-folder"]; code = 200
            case 2: response = ["uploadUrl": "https://demo.up.1drv.com/upload"]; code = 200
            default: response = ["id": "example-file", "name": self.key + ".original", "size": 3]; code = 201
            }
            return (try JSONSerialization.data(withJSONObject: response), try XCTUnwrap(HTTPURLResponse(
                url: XCTUnwrap(request.url), statusCode: code, httpVersion: nil, headerFields: nil)))
        }
        let receipt = try await graph.uploadNewOriginal(bytes: input, staged: staged, accessToken: "test-token")
        XCTAssertEqual(receipt.id, "example-file")
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(sent[0].url?.host, "graph.microsoft.com")
        XCTAssertEqual(sent[0].url?.path, "/v1.0/me/drive/special/approot")
        XCTAssertEqual(sent[1].value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertTrue(sent[1].url?.path.contains("example-folder") ?? false)
        let body = try XCTUnwrap(sent[1].httpBody)
        let session = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [String: String]])
        XCTAssertEqual(session["item"]?["@microsoft.graph.conflictBehavior"], "fail")
        XCTAssertNil(sent[2].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(sent[2].value(forHTTPHeaderField: "Content-Range"), "bytes 0-2/3")
    }

    func testRejectsChangedBytesBeforeAnyProviderRequest() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let input = parent.appendingPathComponent("fixture")
        try Data("abc".utf8).write(to: input)
        let wrong = StagedResource(objectKey: key, sha256: key, byteCount: 3, directoryName: "fixture")
        let graph = OneDriveAppFolder { _ in XCTFail("Unexpected provider request"); throw OneDriveError.incomplete }
        do {
            _ = try await graph.uploadNewOriginal(bytes: input, staged: wrong, accessToken: "test-token")
            XCTFail("Expected verification failure")
        } catch let error as OneDriveError {
            XCTAssertEqual(error, .invalidCandidate)
        }
    }
}
#endif
