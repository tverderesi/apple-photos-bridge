import Foundation
import XCTest
@testable import PhotosBridgeCore

final class TransferPlanReviewTests: XCTestCase {
    private let destination = TransferDestination(provider: .oneDrive, accountID: "test-account", folderID: "test-folder")

    private func resource(_ digit: String, bytes: Int, hash: String = "f") -> StagedResource {
        StagedResource(objectKey: String(repeating: digit, count: 64), sha256: String(repeating: hash, count: 64),
                       byteCount: bytes, directoryName: "staged-fixture")
    }

    func testPreviewDisplaysExactDestinationAndResourceOrderWithoutOpeningFiles() throws {
        let first = resource("a", bytes: 10)
        let second = resource("b", bytes: 5)
        let plan = TransferPlan(destination: destination, originals: [first, second])
        let review = try TransferPlanReview(plan: plan)

        XCTAssertEqual(review.destination, destination)
        XCTAssertEqual(review.resources.map(\.objectKey), [first.objectKey, second.objectKey])
        XCTAssertEqual(review.resources.map(\.byteCount), [10, 5])
        XCTAssertEqual(review.totalBytes, 15)
    }

    func testInvalidPlansCannotBeReviewed() {
        let first = resource("a", bytes: 1)
        let invalid = [
            TransferPlan(destination: destination, originals: []),
            TransferPlan(destination: destination, originals: [first, first]),
            TransferPlan(destination: destination, originals: [resource("a", bytes: 0)]),
            TransferPlan(destination: destination, originals: [resource("a", bytes: 1, hash: "x")]),
            TransferPlan(destination: destination, originals: [resource("a", bytes: .max), resource("b", bytes: 1)]),
            TransferPlan(destination: TransferDestination(provider: .oneDrive, accountID: "test-account",
                                                          folderID: "../test-folder"), originals: [first])
        ]
        for plan in invalid {
            XCTAssertThrowsError(try TransferPlanReview(plan: plan)) {
                XCTAssertEqual($0 as? TransferFailure, .invalidPlan)
            }
        }
    }

    func testReviewDoesNotApproveAndReviewFromAnotherPlanCannotBeReplayed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = resource("a", bytes: 1)
        let plan = TransferPlan(destination: destination, originals: [first])
        let review = try TransferPlanReview(plan: plan)
        let journal = try TransferJournal(plan: plan, directory: root)
        let driver = NoIOFixtureDriver(destination: destination)

        do {
            _ = try await journal.run(exact: plan, driver: driver)
            XCTFail("Preview is not approval")
        } catch let error as TransferFailure { XCTAssertEqual(error, .consentMismatch) }
        XCTAssertEqual(driver.calls, 0)

        let changedDestination = TransferDestination(provider: .oneDrive, accountID: "other-account", folderID: "test-folder")
        struct StoredPlan: Encodable {
            let id: UUID
            let destination: TransferDestination
            let originals: [StagedResource]
        }
        func restoreWithSameID(destination: TransferDestination, file: StagedResource) throws -> TransferPlan {
            let fixture = StoredPlan(id: plan.id, destination: destination, originals: [file])
            return try JSONDecoder().decode(TransferPlan.self, from: JSONEncoder().encode(fixture))
        }
        let changes = [
            try restoreWithSameID(destination: changedDestination, file: first),
            try restoreWithSameID(destination: destination, file: resource("a", bytes: 1, hash: "d")),
            TransferPlan(destination: destination, originals: [first])
        ]
        for changed in changes {
            do {
                try await journal.approve(reviewed: TransferPlanReview(plan: changed))
                XCTFail("Approval cannot carry over to another plan")
            } catch let error as TransferFailure { XCTAssertEqual(error, .consentMismatch) }
        }

        try await journal.approve(reviewed: review)
        let steps = try await journal.run(exact: plan, driver: driver)
        XCTAssertEqual(steps.first?.state, .checking)
        XCTAssertEqual(driver.calls, 2)
    }
}

private final class NoIOFixtureDriver: TransferDriver {
    let destination: TransferDestination
    var calls = 0

    init(destination: TransferDestination) { self.destination = destination }

    func reserve(_ file: StagedResource) async throws -> String { calls += 1; return "fixture-id" }
    func verify(_ id: String, _ file: StagedResource) async throws -> TransferStatus { calls += 1; return .uncertain }
    func create(_ id: String, _ file: StagedResource) async throws -> TransferStatus { calls += 1; return .uncertain }
}
