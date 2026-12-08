import XCTest
@testable import PhotosBridgeCore

final class StubLibrary: ReadOnlyLibrary {
    var permission: LibraryAccess = .notDetermined
    var prompts = 0
    var reads = 0
    func access() -> LibraryAccess { permission }
    func requestAccess() async -> LibraryAccess { prompts += 1; permission = .limited; return permission }
    func albums(offset: Int, limit: Int) throws -> [Album] {
        reads += 1
        return [Album(id: String(repeating: "a", count: 64), name: "Fixture")]
    }
    func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo] {
        reads += 1
        return [Photo(id: String(repeating: "b", count: 64), mediaType: "image", resources: [
            OriginalResource(index: 0, kind: 1, contentType: "public.jpeg")])]
    }
}

final class BridgeTests: XCTestCase {
    func testReadsDoNotPromptAndPermissionMustBeExplicit() async throws {
        let fixture = StubLibrary()
        let bridge = BrowseLibrary(fixture)
        XCTAssertThrowsError(try bridge.albums(offset: 0, limit: 20))
        XCTAssertEqual(fixture.prompts, 0)
        XCTAssertEqual(fixture.reads, 0)
        let granted = await bridge.requestPermissionLocally()
        XCTAssertEqual(granted, .limited)
        XCTAssertEqual(try bridge.albums(offset: 0, limit: 20).count, 1)
        let unchanged = await bridge.requestPermissionLocally()
        XCTAssertEqual(unchanged, .limited)
        XCTAssertEqual(fixture.prompts, 1)
        fixture.permission = .denied
        XCTAssertThrowsError(try bridge.albums(offset: 0, limit: 20))
        XCTAssertEqual(fixture.reads, 1)
    }

    func testRejectsInvalidPagingAndIDsWithoutReading() throws {
        let fixture = StubLibrary()
        fixture.permission = .authorized
        let bridge = BrowseLibrary(fixture)
        XCTAssertThrowsError(try bridge.albums(offset: Int.max, limit: 1))
        XCTAssertThrowsError(try bridge.albums(offset: 0, limit: 101))
        XCTAssertThrowsError(try bridge.photos(albumID: "/not/an/album", offset: 0, limit: 20))
        XCTAssertEqual(fixture.reads, 0)
        let asset = try XCTUnwrap(bridge.photos(albumID: String(repeating: "a", count: 64), offset: 0, limit: 1).first)
        XCTAssertEqual(asset.resources.first?.contentType, "public.jpeg")
    }

    func testCopyInventoryListsOriginalsWithoutStaging() throws {
        let fixture = StubLibrary()
        fixture.permission = .authorized
        let albumID = String(repeating: "a", count: 64)
        let inventory = try BrowseLibrary(fixture).inspectCopyInventory(albumID: albumID)
        XCTAssertEqual(inventory.albumID, albumID)
        XCTAssertEqual(inventory.resources.first?.resource.contentType, "public.jpeg")
        XCTAssertEqual(fixture.reads, 1)
        XCTAssertEqual(fixture.prompts, 0)
    }

    func testCopyDecisionsNeverOverwriteAnExistingObject() {
        let key = String(repeating: "a", count: 64)
        let checksum = String(repeating: "b", count: 64)
        let candidate = CopyCandidate(objectKey: key, sha256: checksum)
        let changed = CopyCandidate(objectKey: key, sha256: String(repeating: "c", count: 64))
        XCTAssertEqual(CopyPlanner.decide(candidate, existing: nil), .create)
        XCTAssertEqual(CopyPlanner.decide(candidate, existing: candidate), .alreadyCopied)
        XCTAssertEqual(CopyPlanner.decide(candidate, existing: changed), .conflict)
        XCTAssertEqual(CopyPlanner.decide(CopyCandidate(objectKey: key, sha256: ""), existing: nil), .invalid)
    }
}
