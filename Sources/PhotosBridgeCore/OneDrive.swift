import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum OneDriveError: Error, Equatable {
    case invalidCandidate, authRequired, conflict, rejectedUploadHost, invalidResponse, incomplete
}

/// A provisioned delegated access token must have only the app-folder scope.
/// This class has no credential prompts or background jobs and never starts on its own.
public struct OneDriveAppFolder {
    public typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let request: Transport
    public init(request: @escaping Transport) { self.request = request }

    private static let graph = "https://graph.microsoft.com/v1.0"
    public static let delegatedScope = "Files.ReadWrite.AppFolder"
    private static let chunkSize = 10 * 320 * 1024

    public struct Receipt: Codable, Equatable {
        public let id: String
        public let name: String
        public let size: Int
    }

    private struct Folder: Decodable { let id: String }
    private struct Upload: Decodable { let uploadUrl: URL }
    private struct Progress: Decodable { let nextExpectedRanges: [String] }

    private func graphRequest(_ path: String, token: String) throws -> URLRequest {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw OneDriveError.authRequired }
        guard let url = URL(string: Self.graph + path) else { throw OneDriveError.invalidResponse }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return r
    }

    public func uploadNewOriginal(bytes file: URL, staged: StagedResource, accessToken: String, selectedFolderID: String? = nil) async throws -> Receipt {
        guard CopyPlanner.decide(CopyCandidate(objectKey: staged.objectKey, sha256: staged.sha256), existing: nil) == .create,
            staged.byteCount > 0, file.isFileURL else { throw OneDriveError.invalidCandidate }
        #if canImport(CryptoKit)
        let verified = try LocalFileDigest.hash(file)
        guard verified.sha256 == staged.sha256, verified.byteCount == staged.byteCount else {
            throw OneDriveError.invalidCandidate
        }
        #else
        throw OneDriveError.invalidCandidate
        #endif

        let (folderData, folderResponse) = try await request(graphRequest("/me/drive/special/approot", token: accessToken))
        try accepted(folderResponse.statusCode, expected: [200])
        let folderID = try JSONDecoder().decode(Folder.self, from: folderData).id
        guard selectedFolderID == nil || folderID == selectedFolderID else { throw OneDriveError.conflict }
        guard !folderID.isEmpty, folderID.utf8.count <= 256,
            folderID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [33, 45, 95, 46].contains($0) }) else { throw OneDriveError.invalidResponse }

        let fileName = staged.objectKey + ".original"
        var session = try graphRequest("/me/drive/items/\(folderID):/\(fileName):/createUploadSession", token: accessToken)
        session.httpMethod = "POST"
        session.setValue("application/json", forHTTPHeaderField: "Content-Type")
        session.httpBody = try JSONSerialization.data(withJSONObject: [
            "item": ["@microsoft.graph.conflictBehavior": "fail", "name": fileName]
        ])
        let (sessionData, sessionResponse) = try await request(session)
        try accepted(sessionResponse.statusCode, expected: [200, 201])
        let uploadURL = try JSONDecoder().decode(Upload.self, from: sessionData).uploadUrl
        guard uploadURL.scheme == "https", let host = uploadURL.host?.lowercased(),
            host.hasSuffix(".up.1drv.com"), uploadURL.port == nil,
            uploadURL.user == nil, uploadURL.password == nil, uploadURL.fragment == nil else {
            throw OneDriveError.rejectedUploadHost
        }

        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var offset = 0
        #if canImport(CryptoKit)
        var streamedDigest = SHA256()
        #endif
        while offset < staged.byteCount {
            let expected = min(Self.chunkSize, staged.byteCount - offset)
            guard let data = try input.read(upToCount: expected), data.count == expected else {
                throw OneDriveError.incomplete
            }
            let after = offset + data.count
            #if canImport(CryptoKit)
            streamedDigest.update(data: data)
            if after == staged.byteCount {
                let streamedHash = streamedDigest.finalize().map { String(format: "%02x", $0) }.joined()
                guard streamedHash == staged.sha256 else { throw OneDriveError.invalidCandidate }
            }
            #endif
            var put = URLRequest(url: uploadURL, timeoutInterval: 120)
            put.httpMethod = "PUT"
            put.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
            put.setValue("bytes \(offset)-\(after - 1)/\(staged.byteCount)", forHTTPHeaderField: "Content-Range")
            put.httpBody = data
            let (dataResponse, response) = try await request(put)
            if after == staged.byteCount {
                try accepted(response.statusCode, expected: [200, 201])
                let receipt = try JSONDecoder().decode(Receipt.self, from: dataResponse)
                guard !receipt.id.isEmpty, receipt.name == fileName, receipt.size == staged.byteCount else {
                    throw OneDriveError.invalidResponse
                }
                return receipt
            }
            try accepted(response.statusCode, expected: [202])
            let progress = try JSONDecoder().decode(Progress.self, from: dataResponse)
            guard progress.nextExpectedRanges == ["\(after)-"] else { throw OneDriveError.incomplete }
            offset = after
        }
        throw OneDriveError.incomplete
    }

    private func accepted(_ code: Int, expected: Set<Int>) throws {
        if code == 401 || code == 403 { throw OneDriveError.authRequired }
        if code == 409 || code == 412 { throw OneDriveError.conflict }
        guard expected.contains(code) else { throw OneDriveError.invalidResponse }
    }
}
