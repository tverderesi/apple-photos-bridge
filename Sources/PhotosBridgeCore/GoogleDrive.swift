import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum GoogleDriveError: Error, Equatable { case invalidInput, invalidResponse, authRequired, conflict }

/// File-ID allocation and reconciliation for a future resumable uploader.
/// Never treats a 409 or name match as proof that the bytes were transferred.
public struct GoogleDriveCreateIdentity {
    public static let delegatedScope = "https://www.googleapis.com/auth/drive.file"
    public typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let request: Transport
    public init(request: @escaping Transport) { self.request = request }

    private struct IDs: Decodable { let ids: [String] }
    private struct Receipt: Decodable {
        let id: String
        let size: String
        let sha256Checksum: String
        let parents: [String]
        let trashed: Bool
    }

    public func reserveID(accessToken: String) async throws -> String {
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/generateIds?count=1&space=drive&type=files")!
        let (data, response) = try await request(makeRequest(url, accessToken))
        try verifyStatus(response.statusCode)
        let ids = try JSONDecoder().decode(IDs.self, from: data).ids
        guard ids.count == 1, let id = ids.first, isOpaqueID(id) else { throw GoogleDriveError.invalidResponse }
        return id
    }

    public func verifyExisting(
        reservedID: String, selectedFolderID: String, expected: StagedResource, accessToken: String
    ) async throws -> Bool {
        guard isOpaqueID(reservedID), isOpaqueID(selectedFolderID),
              CopyPlanner.decide(CopyCandidate(objectKey: expected.objectKey, sha256: expected.sha256), existing: nil) == .create,
              expected.byteCount > 0 else { throw GoogleDriveError.invalidInput }
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(reservedID)?fields=id,size,sha256Checksum,parents,trashed")!
        let (data, response) = try await request(makeRequest(url, accessToken))
        if response.statusCode == 404 { return false }
        try verifyStatus(response.statusCode)
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.id == reservedID, receipt.parents == [selectedFolderID], receipt.trashed == false,
              Int(receipt.size) == expected.byteCount,
              receipt.sha256Checksum.lowercased() == expected.sha256 else { throw GoogleDriveError.conflict }
        return true
    }

    private func makeRequest(_ url: URL, _ token: String) throws -> URLRequest {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw GoogleDriveError.authRequired
        }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return req
    }

    private func verifyStatus(_ code: Int) throws {
        if code == 401 || code == 403 { throw GoogleDriveError.authRequired }
        guard code == 200 else { throw GoogleDriveError.invalidResponse }
    }

    private func isOpaqueID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95].contains($0)
        }
    }
}
