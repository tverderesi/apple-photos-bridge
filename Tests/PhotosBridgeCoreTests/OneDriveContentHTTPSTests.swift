import XCTest
@testable import PhotosBridgeCore

#if os(macOS)
final class OneDriveContentHTTPSTests: XCTestCase {
    private struct FixtureIterator: AsyncIteratorProtocol {
        struct Disconnected: Error {}
        var remaining: [UInt8]
        var failAfterBytes = false

        mutating func next() async throws -> UInt8? {
            if !remaining.isEmpty { return remaining.removeFirst() }
            if failAfterBytes { throw Disconnected() }
            return nil
        }
    }

    func testRequestUsesOnlyPreauthorizedURLAndNoCallerHeaders() throws {
        let url = try XCTUnwrap(URL(string: "https://unit.files.1drv.com/content?fake=fixture"))
        var input = URLRequest(url: url)
        input.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        input.setValue("https://example.invalid", forHTTPHeaderField: "Referer")
        let clean = try OneDriveContentHTTPS.contentRequest(input)
        XCTAssertEqual(clean.url, url)
        XCTAssertEqual(clean.httpMethod, "GET")
        XCTAssertNotEqual(clean.httpShouldHandleCookies, true)
        XCTAssertEqual(clean.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertTrue(clean.allHTTPHeaderFields?.isEmpty ?? true)
    }

    func testRejectsUnsafeRequestsBeforeOpeningNetwork() throws {
        let urls = [
            "http://unit.files.1drv.com/content", "https://files.1drv.com/content",
            "https://unit.files.1drv.com.example.invalid/content",
            "https://unit.files.1drv.com:444/content", "https://user@unit.files.1drv.com/content",
            "https://unit.files.1drv.com/content#fragment"
        ]
        // Test the gate directly so even a failing regression never contacts these hosts.
        for raw in urls {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertThrowsError(try OneDriveContentHTTPS.contentRequest(URLRequest(url: url)), raw) {
                guard case ProviderTransportError.invalidURL = $0 else { return XCTFail("Wrong error") }
            }
        }
        for header in ["Authorization", "Cookie"] {
            let url = try XCTUnwrap(URL(string: "https://unit.files.1drv.com/content"))
            var input = URLRequest(url: url)
            input.setValue("fixture", forHTTPHeaderField: header)
            XCTAssertThrowsError(try OneDriveContentHTTPS.contentRequest(input))
        }
        var post = URLRequest(url: try XCTUnwrap(URL(string: "https://unit.files.1drv.com/content")))
        post.httpMethod = "POST"
        XCTAssertThrowsError(try OneDriveContentHTTPS.contentRequest(post))
    }

    func testBoundedChunksIncludeOneBytePastExpectedSize() async throws {
        let lifetime = ContentReadLifetime {}
        let reader = ContentChunkReader(FixtureIterator(remaining: [1, 2, 3, 4, 5]), lifetime: lifetime)
        let first = try await reader.next(2)
        let second = try await reader.next(2)
        let excess = try await reader.next(1)
        let eof = try await reader.next(1)
        let repeatedEOF = try await reader.next(1)
        XCTAssertEqual(first, Data([1, 2]))
        XCTAssertEqual(second, Data([3, 4]))
        XCTAssertEqual(excess, Data([5]))
        XCTAssertNil(eof)
        XCTAssertNil(repeatedEOF)
    }

    func testDisconnectionDoesNotReturnPartialChunk() async throws {
        let lifetime = ContentReadLifetime {}
        let reader = ContentChunkReader(FixtureIterator(remaining: [1], failAfterBytes: true), lifetime: lifetime)
        do {
            _ = try await reader.next(2)
            XCTFail("Returned a partial chunk")
        } catch ProviderTransportError.requestFailed {}
        XCTAssertTrue(lifetime.isClosed)
        do {
            _ = try await reader.next(1)
            XCTFail("Read after failure")
        } catch is CancellationError {}
    }

    func testInvalidLimitAndExplicitClose() async throws {
        let lifetime = ContentReadLifetime {}
        let reader = ContentChunkReader(FixtureIterator(remaining: [1]), lifetime: lifetime)
        for limit in [0, 65537] {
            do {
                _ = try await reader.next(limit)
                XCTFail("Accepted invalid limit")
            } catch ProviderTransportError.invalidResponse {}
        }
        lifetime.close()
        lifetime.close()
        do {
            _ = try await reader.next(1)
            XCTFail("Read after close")
        } catch is CancellationError {}
    }
}
#endif
