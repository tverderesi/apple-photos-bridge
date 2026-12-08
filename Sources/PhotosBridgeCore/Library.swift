import Foundation

public enum LibraryAccess: String, Codable {
    case notDetermined, denied, restricted, limited, authorized, unavailable

    public var canRead: Bool { self == .authorized || self == .limited }
}

public struct Album: Codable, Equatable {
    public let id: String
    public let name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public struct OriginalResource: Codable, Equatable {
    public let index: Int
    public let kind: Int
    public let contentType: String
    public init(index: Int, kind: Int, contentType: String) {
        self.index = index; self.kind = kind; self.contentType = contentType
    }
}

public struct Photo: Codable, Equatable {
    public let id: String
    public let mediaType: String
    public let resources: [OriginalResource]
    public let isLivePhoto: Bool?
    public init(id: String, mediaType: String, resources: [OriginalResource], isLivePhoto: Bool? = nil) {
        self.id = id; self.mediaType = mediaType; self.resources = resources; self.isLivePhoto = isLivePhoto
    }
}

public protocol ReadOnlyLibrary {
    func access() -> LibraryAccess
    func requestAccess() async -> LibraryAccess
    func albums(offset: Int, limit: Int) throws -> [Album]
    func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo]
}

public enum LibraryError: String, Error { case permissionRequired, invalidPage, unknownAlbum, unsupported }

public final class BrowseLibrary {
    private let library: any ReadOnlyLibrary
    public init(_ library: any ReadOnlyLibrary) { self.library = library }
    public func status() -> LibraryAccess { library.access() }

    public func requestPermissionLocally() async -> LibraryAccess {
        let current = library.access()
        return current == .notDetermined ? await library.requestAccess() : current
    }

    func validate(offset: Int, limit: Int) throws {
        guard offset >= 0 && (1...100).contains(limit) && offset <= Int.max - limit else {
            throw LibraryError.invalidPage
        }
        guard library.access().canRead else { throw LibraryError.permissionRequired }
    }

    public func albums(offset: Int, limit: Int) throws -> [Album] {
        try validate(offset: offset, limit: limit)
        return try library.albums(offset: offset, limit: limit)
    }

    public func photos(albumID: String, offset: Int, limit: Int) throws -> [Photo] {
        try validate(offset: offset, limit: limit)
        guard albumID.utf8.count == 64 && albumID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw LibraryError.unknownAlbum
        }
        return try library.photos(albumID: albumID, offset: offset, limit: limit)
    }
}
