import Foundation
import XCTest
@testable import PhotosBridgeCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class GoogleDriveTests: XCTestCase {
    func testReserveThenVerifyIDContentAndFolder() async throws {
        let checksum = String(repeating: "b", count: 64)
        let candidate = StagedResource(objectKey: String(repeating: "a", count: 64),
            sha256: checksum, byteCount: 3, directoryName: "fixture")
        var calls: [URLRequest] = []
        let drive = GoogleDriveCreateIdentity { request in
            calls.append(request)
            let response: [String: Any] = calls.count == 1 ? ["ids": ["file_fixture"]] :
                ["id": "file_fixture", "size": "3", "sha256Checksum": checksum, "parents": ["folder_fixture"], "trashed": false]
            return (try JSONSerialization.data(withJSONObject: response), try XCTUnwrap(HTTPURLResponse(
                url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let id = try await drive.reserveID(accessToken: "fixture-token")
        let exists = try await drive.verifyExisting(reservedID: id, selectedFolderID: "folder_fixture",
            expected: candidate, accessToken: "fixture-token")
        XCTAssertTrue(exists)
        XCTAssertEqual(calls.map { $0.url?.host }, ["www.googleapis.com", "www.googleapis.com"])
        XCTAssertTrue(calls.allSatisfy { $0.httpMethod == "GET" })
    }

    #if canImport(CryptoKit)
    func testUploadWithReservedIDAndDoNotDuplicateOnRetry() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let staged = try await LocalOriginalSpool.stage(key: String(repeating: "a", count: 64), in: parent) {
            try Data("abc".utf8).write(to: $0)
        }
        let input = parent.appendingPathComponent(staged.directoryName).appendingPathComponent("original")
        var sent: [URLRequest] = []
        var wrote = false
        let drive = GoogleDriveCreateIdentity { req in
            sent.append(req)
            var code = 200
            var headers: [String: String] = [:]
            var response = Data()
            switch req.httpMethod {
            case "GET":
                if wrote {
                    response = try JSONSerialization.data(withJSONObject: ["id": "reserved", "parents": ["folder"],
                        "size": "3", "sha256Checksum": staged.sha256, "trashed": false])
                } else { code = 404 }
            case "POST":
                headers["Location"] = "https://www.googleapis.com/upload/drive/v3/files?upload_id=fixture"
            case "PUT":
                code = 201
                wrote = true
            default:
                XCTFail("Unexpected HTTP method")
            }
            return (response, try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(req.url), statusCode: code,
                httpVersion: nil, headerFields: headers)))
        }
        try await drive.uploadNewOriginal(bytes: input, staged: staged, reservedID: "reserved", selectedFolderID: "folder",
                                         accessToken: "fixture-token")
        try await drive.uploadNewOriginal(bytes: input, staged: staged, reservedID: "reserved", selectedFolderID: "folder",
                                         accessToken: "fixture-token")
        XCTAssertEqual(sent.map(\.httpMethod), ["GET", "POST", "PUT", "GET", "GET"])
        XCTAssertNil(sent[2].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(sent[2].value(forHTTPHeaderField: "Content-Range"), "bytes 0-2/3")
        let body = try XCTUnwrap(sent[1].httpBody)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(metadata["id"] as? String, "reserved")
        XCTAssertEqual(metadata["parents"] as? [String], ["folder"])
    }
    #endif

    func testMissingDigestIsNotAConfirmedCopy() async throws {
        let candidate = StagedResource(objectKey: String(repeating: "a", count: 64),
            sha256: String(repeating: "b", count: 64), byteCount: 3, directoryName: "fixture")
        let drive = GoogleDriveCreateIdentity { req in
            (Data(#"{"id":"file_fixture","size":"3","parents":["folder_fixture"],"trashed":false}"#.utf8),
                try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(req.url), statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        do {
            _ = try await drive.verifyExisting(reservedID: "file_fixture", selectedFolderID: "folder_fixture",
                expected: candidate, accessToken: "fixture-token")
            XCTFail("A missing provider digest must not verify a copy")
        } catch let error as GoogleDriveError {
            XCTAssertEqual(error, .conflict)
        }
    }
}
