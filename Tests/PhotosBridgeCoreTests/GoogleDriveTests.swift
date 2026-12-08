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
