import Foundation
import XCTest
@testable import PhotosBridgeCore

private enum Interrupted: Error { case afterUpload }
private final class FixtureDriver: TransferDriver {
    let destination: TransferDestination
    var writes = 0
    var reservations = 0
    var uncertain = false
    var remote: TransferReceipt?
    init(_ target: TransferDestination) { destination = target }
    func reserve(_ file: StagedResource) async throws -> String { reservations += 1; return "reserved-fixture" }
    func verify(_ id: String, _ file: StagedResource) async throws -> TransferStatus {
        if uncertain { return .uncertain }
        if let remote { return .verified(remote) }
        return .absent
    }
    func create(_ id: String, _ file: StagedResource) async throws -> TransferStatus {
        writes += 1
        remote = TransferReceipt(remoteID: id, destination: destination, sha256: file.sha256, byteCount: file.byteCount)
        throw Interrupted.afterUpload
    }
}

final class TransferJournalTests: XCTestCase {
    let target = TransferDestination(provider: .googleDrive, accountID: "fake-account", folderID: "fake-folder")
    let file = StagedResource(objectKey: String(repeating: "a", count: 64), sha256: String(repeating: "b", count: 64),
                              byteCount: 3, directoryName: "fixture")
    func testResumeAfterLostReplyWithoutDuplicateWriting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = TransferPlan(destination: target, originals: [file])
        let driver = FixtureDriver(target)
        let journal = try TransferJournal(plan: plan, directory: root)
        do {
            _ = try await journal.run(exact: plan, driver: driver)
            XCTFail("An unapproved plan must not upload.")
        } catch let error as TransferFailure { XCTAssertEqual(error, .consentMismatch) }
        XCTAssertEqual(driver.reservations, 0)
        try await journal.approve(exact: plan)
        let different = FixtureDriver(TransferDestination(provider: .googleDrive, accountID: "wrong", folderID: target.folderID))
        do {
            _ = try await journal.run(exact: plan, driver: different)
            XCTFail("Approval must not move to another account.")
        } catch let error as TransferFailure { XCTAssertEqual(error, .consentMismatch) }
        XCTAssertEqual(different.reservations, 0)
        do {
            _ = try await journal.run(exact: plan, driver: driver)
            XCTFail("Simulated provider write loses the reply.")
        } catch Interrupted.afterUpload {}
        let resumed = try TransferJournal(plan: plan, directory: root)
        let checkpoint = await resumed.checkpoints().first
        XCTAssertEqual(checkpoint?.state, .checking)
        XCTAssertEqual(checkpoint?.reservation, "reserved-fixture")
        driver.uncertain = true
        let uncertain = try await resumed.run(exact: plan, driver: driver)
        XCTAssertEqual(uncertain.first?.state, .checking)
        driver.uncertain = false
        let recovered = try await resumed.run(exact: plan, driver: driver)
        XCTAssertEqual(recovered.first?.state, .verified)
        XCTAssertEqual(driver.writes, 1)
        XCTAssertEqual(driver.reservations, 1)
        let reopened = try TransferJournal(plan: plan, directory: root)
        let recalled = try await reopened.run(exact: plan, driver: driver)
        XCTAssertEqual(recalled, recovered)
        XCTAssertEqual(driver.writes, 1)
    }

    func testInvalidRemoteContentNeverCommits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = TransferPlan(destination: target, originals: [file])
        let driver = FixtureDriver(target)
        let journal = try TransferJournal(plan: plan, directory: root)
        try await journal.approve(exact: plan)
        do { _ = try await journal.run(exact: plan, driver: driver) } catch Interrupted.afterUpload {}
        driver.remote = TransferReceipt(remoteID: "reserved-fixture", destination: target,
            sha256: String(repeating: "c", count: 64), byteCount: 3)
        do {
            _ = try await journal.run(exact: plan, driver: driver)
            XCTFail("Mismatched digest must not verify.")
        } catch let error as TransferFailure { XCTAssertEqual(error, .invalidReceipt) }
        let checkpoint = await journal.checkpoints().first
        XCTAssertEqual(checkpoint?.state, .checking)
        XCTAssertEqual(driver.writes, 1)
    }
}
