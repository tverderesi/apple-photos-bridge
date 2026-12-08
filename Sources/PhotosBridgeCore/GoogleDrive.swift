import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum GoogleDriveError: Error, Equatable { case invalidInput, invalidResponse, authRequired, conflict, interrupted }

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

    #if canImport(CryptoKit)
    /// The caller must persist reservedID before calling this operation. Retrying with the same ID never
    /// creates a second Drive file. It may resend chunks to a new session instead of resuming bytewise.
    public func uploadNewOriginal(
        bytes file: URL, staged: StagedResource, reservedID: String, selectedFolderID: String, accessToken: String
    ) async throws {
        guard file.isFileURL else { throw GoogleDriveError.invalidInput }
        let original = try LocalFileDigest.hash(file)
        guard original.sha256 == staged.sha256, original.byteCount == staged.byteCount else {
            throw GoogleDriveError.invalidInput
        }
        if try await verifyExisting(reservedID: reservedID, selectedFolderID: selectedFolderID,
                                    expected: staged, accessToken: accessToken) { return }
        let start = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!
        var initRequest = try makeRequest(start, accessToken)
        initRequest.httpMethod = "POST"
        initRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        initRequest.setValue("application/octet-stream", forHTTPHeaderField: "X-Upload-Content-Type")
        initRequest.setValue(String(staged.byteCount), forHTTPHeaderField: "X-Upload-Content-Length")
        initRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "id": reservedID, "name": staged.objectKey + ".original", "parents": [selectedFolderID]
        ])
        let (_, initiated) = try await request(initRequest)
        if initiated.statusCode == 409 {
            if try await verifyExisting(reservedID: reservedID, selectedFolderID: selectedFolderID,
                                        expected: staged, accessToken: accessToken) { return }
            throw GoogleDriveError.conflict
        }
        try verifyStatus(initiated.statusCode)
        guard let location = initiated.value(forHTTPHeaderField: "Location"), let session = URL(string: location),
            session.scheme == "https", session.host == "www.googleapis.com",
            session.path == "/upload/drive/v3/files", session.port == nil,
            session.user == nil, session.password == nil, session.fragment == nil else {
            throw GoogleDriveError.invalidResponse
        }

        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = 0
        var digest = SHA256()
        let chunkSize = 4 * 1024 * 1024
        while offset < staged.byteCount {
            let length = min(chunkSize, staged.byteCount - offset)
            guard let data = try handle.read(upToCount: length), data.count == length else {
                throw GoogleDriveError.interrupted
            }
            let after = offset + length
            digest.update(data: data)
            if after == staged.byteCount {
                let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
                guard hash == staged.sha256 else { throw GoogleDriveError.invalidInput }
            }
            var put = URLRequest(url: session, timeoutInterval: 120)
            put.httpMethod = "PUT"
            put.setValue(String(length), forHTTPHeaderField: "Content-Length")
            put.setValue("bytes \(offset)-\(after - 1)/\(staged.byteCount)", forHTTPHeaderField: "Content-Range")
            put.httpBody = data
            let (_, status) = try await request(put)
            if status.statusCode == 409 {
                if try await verifyExisting(reservedID: reservedID, selectedFolderID: selectedFolderID,
                                            expected: staged, accessToken: accessToken) { return }
                throw GoogleDriveError.conflict
            }
            if after == staged.byteCount {
                guard [200, 201].contains(status.statusCode) else { throw GoogleDriveError.interrupted }
                guard try await verifyExisting(reservedID: reservedID, selectedFolderID: selectedFolderID,
                                               expected: staged, accessToken: accessToken) else {
                    throw GoogleDriveError.interrupted
                }
                return
            }
            guard status.statusCode == 308, status.value(forHTTPHeaderField: "Range") == "bytes=0-\(after - 1)" else {
                throw GoogleDriveError.interrupted
            }
            offset = after
        }
        throw GoogleDriveError.interrupted
    }
    #endif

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
