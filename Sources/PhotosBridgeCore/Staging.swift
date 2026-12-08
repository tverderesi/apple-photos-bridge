import Foundation

public struct StageSelection: Codable, Equatable {
    public let albumID: String
    public let photoID: String
    public let resource: OriginalResource
    public init(albumID: String, photoID: String, resource: OriginalResource) {
        self.albumID = albumID; self.photoID = photoID; self.resource = resource
    }
}

public struct StagedResource: Codable, Equatable {
    public let objectKey: String
    public let sha256: String
    public let byteCount: Int
    public let directoryName: String
    public init(objectKey: String, sha256: String, byteCount: Int, directoryName: String) {
        self.objectKey = objectKey; self.sha256 = sha256; self.byteCount = byteCount; self.directoryName = directoryName
    }
}

public protocol OriginalStager {
    func stage(_ selection: StageSelection, in directory: URL) async throws -> StagedResource
}

public enum StageError: String, Error { case invalidSelection, resourceUnavailable, invalidDirectory, emptyResource }

#if canImport(CryptoKit)
import CryptoKit

public extension StageSelection {
    /// Keep the exact existing v1 object identity across staging and receipt evaluation.
    var objectKey: String {
        let parts = [photoID, String(resource.index), String(resource.kind), resource.contentType]
        return SHA256.hash(data: Data(("photos-bridge/v1/resource/" + parts.joined(separator: "/")).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

public enum LocalOriginalSpool {
    public static func stage(key: String, in directory: URL, writeOriginal: (URL) async throws -> Void) async throws -> StagedResource {
        guard key.utf8.count == 64 && key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw StageError.invalidSelection
        }
        let destination = directory.resolvingSymlinksInPath()
        let properties = try destination.resourceValues(forKeys: [.isDirectoryKey])
        guard properties.isDirectory == true else { throw StageError.invalidDirectory }
        let folderName = "photos-stage-" + UUID().uuidString.lowercased()
        let folder = destination.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let temp = folder.appendingPathComponent(".original.partial")
        var committed = false
        defer {
            if !committed { try? FileManager.default.removeItem(at: folder) }
        }

        try await writeOriginal(temp)
        let digest = try LocalFileDigest.hash(temp)
        let final = folder.appendingPathComponent("original")
        try FileManager.default.moveItem(at: temp, to: final)
        let resultManifest = StagedResource(
            objectKey: key,
            sha256: digest.sha256,
            byteCount: digest.byteCount, directoryName: folderName
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(resultManifest).write(to: folder.appendingPathComponent("receipt.json"), options: .withoutOverwriting)
        committed = true
        return resultManifest
    }
}
enum LocalFileDigest {
    static func hash(_ file: URL) throws -> (sha256: String, byteCount: Int) {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hasher = SHA256()
        var byteCount = 0
        while let chunk = try reader.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
            byteCount += chunk.count
        }
        guard byteCount > 0 else { throw StageError.emptyResource }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), byteCount)
    }
}
#endif
