import Foundation
import XCTest
@testable import PhotosBridgeCore

#if canImport(CryptoKit)
private enum FixtureFailure: Error { case lostFinalResponse }

final class ProviderTransferTests: XCTestCase {
    func testGoogleRecoversAckFromCommittedMockUploadWithoutWritingTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = try await LocalOriginalSpool.stage(key: String(repeating: "a", count: 64), in: root) {
            try Data("abc".utf8).write(to: $0)
        }
        let target = TransferDestination(provider: .googleDrive, accountID: "fixture-account", folderID: "fixture-folder")
        let plan = TransferPlan(destination: target, originals: [staged])
        var calls: [String] = []
        var committed = false
        let google = GoogleDriveCreateIdentity { req in
            let url = try XCTUnwrap(req.url)
            let method = try XCTUnwrap(req.httpMethod)
            calls.append(method + " " + url.path)
            var status = 200
            var headers: [String: String] = [:]
            var data = Data()
            if url.path.hasSuffix("generateIds") {
                data = Data(#"{"ids":["reserved-id"]}"#.utf8)
            } else if method == "POST" {
                headers["Location"] = "https://www.googleapis.com/upload/drive/v3/files?upload_id=fixture"
            } else if method == "PUT" {
                XCTAssertEqual(req.httpBody, Data("abc".utf8))
                XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
                committed = true
                throw FixtureFailure.lostFinalResponse
            } else if committed {
                data = try JSONSerialization.data(withJSONObject: [
                    "id": "reserved-id", "size": "3", "sha256Checksum": staged.sha256,
                    "parents": ["fixture-folder"], "trashed": false
                ])
            } else { status = 404 }
            return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status,
                httpVersion: nil, headerFields: headers)))
        }
        let driver = GoogleTransfer(destination: target, api: google, originals: StagedOriginals(root: root)) {
            TransferAuthorization(destination: target, token: "synthetic-test-token")
        }
        let folder = root.appendingPathComponent("journal", isDirectory: true)
        let journal = try TransferJournal(plan: plan, directory: folder)
        try await journal.approve(exact: plan)
        do {
            _ = try await journal.run(exact: plan, driver: driver)
            XCTFail("Expected a simulated dropped acknowledgement")
        } catch FixtureFailure.lostFinalResponse {}
        let reopened = try TransferJournal(plan: plan, directory: folder)
        let completed = try await reopened.run(exact: plan, driver: driver)
        XCTAssertEqual(completed.first?.state, .verified)
        XCTAssertEqual(completed.first?.receipt?.remoteID, "reserved-id")
        XCTAssertEqual(calls, ["GET /drive/v3/files/generateIds", "GET /drive/v3/files/reserved-id",
                              "POST /upload/drive/v3/files", "PUT /upload/drive/v3/files", "GET /drive/v3/files/reserved-id"])
        let file = folder.appendingPathComponent(plan.id.uuidString + ".json")
        let serialized = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(serialized.contains("synthetic-test-token"))
        XCTAssertFalse(serialized.contains("www.googleapis.com"))
        XCTAssertFalse(serialized.contains(root.path))
    }
}
#endif
