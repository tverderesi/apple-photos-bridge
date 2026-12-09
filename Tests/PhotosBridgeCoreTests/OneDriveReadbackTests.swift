import Foundation
import XCTest
@testable import PhotosBridgeCore

#if canImport(CryptoKit)
final class OneDriveReadbackTests: XCTestCase {
    private enum FixtureError: Error { case lostReply }
    private let destination = TransferDestination(provider: .oneDrive, accountID: "test-account", folderID: "test-folder")
    private let id = String(repeating: "a", count: 64)

    private func reply(_ request: URLRequest, status: Int = 200, data: [String: Any] = [:],
                       headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: data), try XCTUnwrap(HTTPURLResponse(
            url: XCTUnwrap(request.url), statusCode: status, httpVersion: nil, headerFields: headers
        )))
    }

    private func readbackGraph(redirect: String = "https://test.files.1drv.com/file?ticket=test",
                               parent: String = "test-folder", status: Int = 200) -> OneDriveAppFolder.Transport {
        { request in
            XCTAssertEqual(request.url?.host, "graph.microsoft.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
            if request.url?.path.hasSuffix("/approot") == true {
                return try self.reply(request, data: ["id": self.destination.folderID])
            }
            if request.url?.path.hasSuffix("/content") == true {
                return try self.reply(request, status: 302, headers: ["Location": redirect])
            }
            return try self.reply(request, status: status, data: [
                "id": "remote-item", "name": self.id + ".original", "size": 3,
                "parentReference": ["id": parent], "file": [:] as [String: Any]
            ])
        }
    }

    func testLostUploadReplyVerifiesRemoteBytesAfterReopeningWithoutUploadingTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = try await LocalOriginalSpool.stage(key: id, in: root) { try Data("abc".utf8).write(to: $0) }
        var uploads = 0
        let api = OneDriveAppFolder { request in
            if request.url?.path.hasSuffix("approot") == true {
                return try self.reply(request, data: ["id": self.destination.folderID])
            }
            if request.httpMethod == "POST" {
                return try self.reply(request, data: ["uploadUrl": "https://demo.up.1drv.com/upload"])
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.httpBody, Data("abc".utf8))
            uploads += 1
            throw FixtureError.lostReply
        }
        var streamClosed = 0
        let readback = OneDriveReadback(graph: readbackGraph()) { request in
            XCTAssertEqual(request.url?.host, "test.files.1drv.com")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            var chunks = [Data("a".utf8), Data("bc".utf8)]
            return OneDriveContentStream(statusCode: 200, next: { limit in
                guard !chunks.isEmpty else { return nil }
                let result = chunks.removeFirst()
                XCTAssertLessThanOrEqual(result.count, limit)
                return result
            }, close: { streamClosed += 1 })
        }
        let driver = OneDriveTransfer(destination: destination, api: api, originals: StagedOriginals(root: root),
                                      authorize: { TransferAuthorization(destination: self.destination, token: "fixture-token") },
                                      readback: readback)
        let plan = TransferPlan(destination: destination, originals: [staged])
        let folder = root.appendingPathComponent("journal")
        let journal = try TransferJournal(plan: plan, directory: folder)
        try await journal.approve(exact: plan)
        do {
            _ = try await journal.run(exact: plan, driver: driver)
            XCTFail("The first response should be lost")
        } catch FixtureError.lostReply {}
        let reopened = try TransferJournal(plan: plan, directory: folder)
        let steps = try await reopened.run(exact: plan, driver: driver)
        XCTAssertEqual(steps.first?.state, .verified)
        XCTAssertEqual(steps.first?.receipt?.remoteID, "remote-item")
        XCTAssertEqual(steps.first?.receipt?.sha256, staged.sha256)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(streamClosed, 1)
    }

    func testRejectsWrongBytesExtraBytesAndPartialResponses() async throws {
        let staged = StagedResource(objectKey: id, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                                    byteCount: 3, directoryName: "fixture")
        let auth = TransferAuthorization(destination: destination, token: "fixture-token")
        for (chunks, fixtureStatus, expected) in [
            (["axc"], 200, "conflict"), (["abc", "!"], 200, "conflict"),
            (["ab"], 200, "uncertain"), (["abc"], 206, "uncertain")
        ] {
            var remaining = chunks.map { Data($0.utf8) }
            var closed = false
            let verifier = OneDriveReadback(graph: readbackGraph()) { _ in
                OneDriveContentStream(statusCode: fixtureStatus, next: { _ in
                    remaining.isEmpty ? nil : remaining.removeFirst()
                }, close: { closed = true })
            }
            let result = try await verifier.verify(staged, destination: destination, authorization: auth)
            switch result {
            case .conflict: XCTAssertEqual(expected, "conflict")
            case .uncertain: XCTAssertEqual(expected, "uncertain")
            default: XCTFail("Partial, conflicting, or extra bytes are not verified")
            }
            XCTAssertTrue(closed)
        }
    }

    func testNeverOpensContentFromAnotherFolderOrUntrustedRedirect() async throws {
        let staged = StagedResource(objectKey: id, sha256: id, byteCount: 3, directoryName: "fixture")
        let auth = TransferAuthorization(destination: destination, token: "fixture-token")
        for (graph, expectConflict) in [
            (readbackGraph(parent: "different-folder"), true),
            (readbackGraph(redirect: "https://test.files.1drv.com.example.invalid/file"), false),
            (readbackGraph(redirect: "https://user@test.files.1drv.com/file"), false)
        ] {
            let verifier = OneDriveReadback(graph: graph) { _ in
                XCTFail("Must not open content for an untrusted target")
                throw FixtureError.lostReply
            }
            let result = try await verifier.verify(staged, destination: destination, authorization: auth)
            switch result {
            case .conflict: XCTAssertTrue(expectConflict)
            case .uncertain: XCTAssertFalse(expectConflict)
            default: XCTFail("Unsafe target must not produce a receipt")
            }
        }
    }

    func testOnlyScopedNotFoundCanPermitACreateOnlyRetry() async throws {
        let staged = StagedResource(objectKey: id, sha256: id, byteCount: 3, directoryName: "fixture")
        let auth = TransferAuthorization(destination: destination, token: "fixture-token")
        for status in [403, 404, 429] {
            let verifier = OneDriveReadback(graph: readbackGraph(status: status)) { _ in
                XCTFail("An unresolved lookup must not open a stream")
                throw FixtureError.lostReply
            }
            let result = try await verifier.verify(staged, destination: destination, authorization: auth)
            switch result {
            case .absent: XCTAssertEqual(status, 404)
            case .uncertain: XCTAssertNotEqual(status, 404)
            default: XCTFail("Expected scoped absence or uncertainty")
            }
        }
    }
}
#endif
