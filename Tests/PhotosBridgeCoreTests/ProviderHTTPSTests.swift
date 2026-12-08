import Foundation
import XCTest
@testable import PhotosBridgeCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ProviderHTTPSTests: XCTestCase {
    func testRefusesUnapprovedHostsAndBearerOnPresignedSession() async throws {
        let transport = ProviderHTTPS()
        let examples = [
            URL(string: "https://example.invalid/upload")!,
            URL(string: "https://fixture.up.1drv.com/upload")!
        ]
        for url in examples {
            var request = URLRequest(url: url)
            request.setValue("Bearer synthetic-test-token", forHTTPHeaderField: "Authorization")
            do {
                _ = try await transport.send(request)
                XCTFail("The request should be rejected before network I/O")
            } catch ProviderTransportError.invalidURL {
                // Both cases must fail before any URLSession operation.
            }
        }
    }
}
