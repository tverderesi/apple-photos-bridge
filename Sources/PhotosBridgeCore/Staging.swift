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
