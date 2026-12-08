import XCTest
@testable import PhotosBridgeCore

#if canImport(CryptoKit)
final class StagingTests: XCTestCase {
    func testStagesKnownBytesAndKeepsSeparateCopies() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let key = String(repeating: "a", count: 64)
        let sample = Data("abc".utf8)
        let result = try await LocalOriginalSpool.stage(key: key, in: parent) { try sample.write(to: $0) }
        let duplicate = try await LocalOriginalSpool.stage(key: key, in: parent) { try sample.write(to: $0) }
        XCTAssertEqual(result.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(result.byteCount, 3)
        XCTAssertEqual(result.sha256, duplicate.sha256)
        XCTAssertNotEqual(result.directoryName, duplicate.directoryName)
        let folder = parent.appendingPathComponent(result.directoryName)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("original")), sample)
        let receipt = try Data(contentsOf: folder.appendingPathComponent("receipt.json"))
        XCTAssertEqual(try JSONDecoder().decode(StagedResource.self, from: receipt), result)
    }

    func testFailedWriterLeavesNoPartialCopy() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        do {
            _ = try await LocalOriginalSpool.stage(key: String(repeating: "a", count: 64), in: parent) {
                try Data("partial".utf8).write(to: $0)
                throw StageError.resourceUnavailable
            }
            XCTFail("staging should have thrown")
        } catch let error as StageError {
            XCTAssertEqual(error, .resourceUnavailable)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), [])
    }
}
#endif
