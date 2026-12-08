#if canImport(CryptoKit)
import Foundation
import XCTest
@testable import PhotosBridgeCore

private final class PairDriver: TransferDriver {
    let destination: TransferDestination
    let missing: String
    var confirmCompanion = false
    var writes = 0

    init(_ destination: TransferDestination, missing: String) {
        self.destination = destination
        self.missing = missing
    }

    func reserve(_ file: StagedResource) async throws -> String { file.objectKey }
    func verify(_ id: String, _ file: StagedResource) async throws -> TransferStatus {
        if id == missing && !confirmCompanion { return .uncertain }
        return .verified(TransferReceipt(remoteID: id, destination: destination,
                                        sha256: file.sha256, byteCount: file.byteCount))
    }
    func create(_ id: String, _ file: StagedResource) async throws -> TransferStatus {
        writes += 1
        return try await verify(id, file)
    }
}

final class AlbumReceiptTests: XCTestCase {
    private let image = StageSelection(albumID: "album", photoID: "live",
        resource: OriginalResource(index: 0, kind: 1, contentType: "public.jpeg"))
    private let companion = StageSelection(albumID: "album", photoID: "live",
        resource: OriginalResource(index: 1, kind: 9, contentType: "com.apple.quicktime-movie"))

    private func inventory(_ selections: [StageSelection], assets: [String] = ["live"]) -> AlbumCopyInventory {
        AlbumCopyInventory(albumID: "album", resources: selections, assetIDs: assets, livePhotoIDs: ["live"])
    }

    func testVerifiedStillAloneDoesNotCompleteLivePhoto() throws {
        let verified = TransferCheckpoint(objectKey: image.objectKey, state: .verified)
        let expected = try AlbumCopyReceipt.summarize(inventory: inventory([image, companion], assets: ["live", "empty"]),
                                                     checkpoints: [verified], unavailableKeys: [])
        XCTAssertEqual(expected.assets.map(\.state), [.pending, .unavailable])
        XCTAssertEqual(expected.assets.first?.resources.map(\.kind), [1, 9])
        let missing = try AlbumCopyReceipt.summarize(inventory: inventory([image]), checkpoints: [verified], unavailableKeys: [])
        XCTAssertEqual(missing.assets.first?.state, .unavailable)
        let cloudOnly = try AlbumCopyReceipt.summarize(inventory: inventory([image, companion]), checkpoints: [verified],
                                                       unavailableKeys: [companion.objectKey])
        XCTAssertEqual(cloudOnly.assets.first?.state, .unavailable)
    }

    func testRejectsEvidenceFromOutsideTheInventory() throws {
        let foreign = TransferCheckpoint(objectKey: String(repeating: "f", count: 64), state: .verified)
        XCTAssertThrowsError(try AlbumCopyReceipt.summarize(inventory: inventory([image, companion]),
                                                            checkpoints: [foreign], unavailableKeys: [])) {
            XCTAssertEqual($0 as? AlbumReceiptError, .mismatchedInventory)
        }
        XCTAssertThrowsError(try AlbumCopyReceipt.summarize(
            inventory: AlbumCopyInventory(albumID: "album", resources: [image]), checkpoints: [], unavailableKeys: [])) {
            XCTAssertEqual($0 as? AlbumReceiptError, .missingInventoryMetadata)
        }
    }

    func testJournalOnlyCompletesPairAfterBothReceiptsAndDoesNotRepeatWrites() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let destination = TransferDestination(provider: .oneDrive, accountID: "fake", folderID: "fixture")
        let plan = TransferPlan(destination: destination, originals: [image, companion].map {
            StagedResource(objectKey: $0.objectKey, sha256: String(repeating: "b", count: 64),
                           byteCount: 42, directoryName: "fixture")
        })
        let journal = try TransferJournal(plan: plan, directory: path)
        let driver = PairDriver(destination, missing: companion.objectKey)
        try await journal.approve(exact: plan)
        _ = try await journal.run(exact: plan, driver: driver)
        let reviewing = try await journal.albumReceipt(for: inventory([image, companion]))
        XCTAssertEqual(reviewing.assets.first?.state, .pending)
        XCTAssertEqual(reviewing.assets.first?.resources.map(\.state), [.verified, .pending])
        driver.confirmCompanion = true
        _ = try await journal.run(exact: plan, driver: driver)
        let finished = try await journal.albumReceipt(for: inventory([image, companion]))
        XCTAssertEqual(finished.assets.first?.state, .verified)
        XCTAssertEqual(driver.writes, 2)
    }
}
#endif
