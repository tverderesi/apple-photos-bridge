import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(CryptoKit)
import CryptoKit

/// A bounded, pull-based byte reader. The caller owns cancellation/cleanup.
public struct OneDriveContentStream {
    public let statusCode: Int
    public let next: (Int) async throws -> Data?
    public let close: () -> Void

    public init(statusCode: Int, next: @escaping (Int) async throws -> Data?, close: @escaping () -> Void) {
        self.statusCode = statusCode
        self.next = next
        self.close = close
    }
}

/// Verifies a create-only copy using scoped Graph metadata and the actual remote bytes.
/// No live content transport or account is configured by this type.
public struct OneDriveReadback {
    private struct Folder: Decodable { let id: String }
    private struct FileItem: Decodable {
        struct FileFacet: Decodable {}
        let id: String
        let name: String
        let size: Int
        let parentReference: Folder
        let file: FileFacet
    }

    private let graph: OneDriveAppFolder.Transport
    private let content: (URLRequest) async throws -> OneDriveContentStream
    private static let chunkSize = 64 * 1024

    /// Both transports must disable automatic redirects and avoid logging request URLs.
    public init(graph: @escaping OneDriveAppFolder.Transport,
                content: @escaping (URLRequest) async throws -> OneDriveContentStream) {
        self.graph = graph
        self.content = content
    }

    public func verify(_ item: StagedResource, destination: TransferDestination,
                       authorization: TransferAuthorization) async throws -> TransferStatus {
        guard destination.provider == .oneDrive,
              CopyPlanner.decide(CopyCandidate(objectKey: item.objectKey, sha256: item.sha256), existing: nil) == .create,
              item.byteCount > 0 else { throw TransferFailure.consentMismatch }
        let token = try authorization.token(for: destination)
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw OneDriveError.authRequired
        }

        let (rootData, rootReply) = try await graph(Self.graphRequest("/me/drive/special/approot", token))
        guard rootReply.statusCode == 200, let root = try? JSONDecoder().decode(Folder.self, from: rootData),
              Self.safeID(root.id), root.id == destination.folderID else { return .uncertain }
        let name = item.objectKey + ".original"
        let (itemData, itemReply) = try await graph(Self.graphRequest(
            "/me/drive/items/\(root.id):/\(name)", token
        ))
        if itemReply.statusCode == 404 {
            // A scoped name lookup missed. A later create still has to be create-only.
            return .absent
        }
        guard itemReply.statusCode == 200,
              let remote = try? JSONDecoder().decode(FileItem.self, from: itemData),
              Self.safeID(remote.id) else { return .uncertain }
        guard remote.parentReference.id == root.id, remote.name == name, remote.size == item.byteCount else {
            return .conflict
        }

        // Do not follow redirects automatically. The second request is new and has no bearer.
        let (_, redirect) = try await graph(Self.graphRequest("/me/drive/items/\(remote.id)/content", token))
        guard redirect.statusCode == 302,
              let location = redirect.value(forHTTPHeaderField: "Location"),
              let url = URL(string: location), url.scheme == "https", url.port == nil,
              let host = url.host?.lowercased(), host.hasSuffix(".files.1drv.com"),
              url.user == nil, url.password == nil, url.fragment == nil else { return .uncertain }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let stream = try await content(request)
        defer { stream.close() }
        guard stream.statusCode == 200 else { return .uncertain }

        var digest = SHA256()
        var remaining = item.byteCount
        while remaining > 0 {
            try Task.checkCancellation()
            let limit = min(Self.chunkSize, remaining)
            guard let bytes = try await stream.next(limit), !bytes.isEmpty else { return .uncertain }
            guard bytes.count <= limit else { return .uncertain }
            digest.update(data: bytes)
            remaining -= bytes.count
        }
        // A matching prefix is not proof of a matching file.
        guard try await stream.next(1) == nil else { return .conflict }
        try Task.checkCancellation()
        let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard hash == item.sha256 else { return .conflict }
        return .verified(TransferReceipt(remoteID: remote.id, destination: destination,
                                         sha256: hash, byteCount: item.byteCount))
    }

    private static func graphRequest(_ path: String, _ token: String) throws -> URLRequest {
        guard let url = URL(string: "https://graph.microsoft.com/v1.0" + path) else {
            throw OneDriveError.invalidResponse
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [33, 45, 95].contains($0)
        }
    }
}
#endif
