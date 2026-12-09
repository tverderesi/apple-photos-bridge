import Foundation

/// Acquired only by an explicit sign-in flow; no credentials are serialized in the journal.
public struct TransferAuthorization {
    public let destination: TransferDestination
    private let secret: String
    public init(destination: TransferDestination, token: String) {
        self.destination = destination; self.secret = token
    }
    func token(for target: TransferDestination) throws -> String {
        guard destination == target else { throw TransferFailure.consentMismatch }
        return secret
    }
}

public struct StagedOriginals {
    private let root: URL
    public init(root: URL) { self.root = root.standardizedFileURL }
    public func url(for item: StagedResource) throws -> URL {
        let prefix = "photos-stage-"
        guard item.directoryName.hasPrefix(prefix),
              UUID(uuidString: String(item.directoryName.dropFirst(prefix.count))) != nil else {
            throw StageError.invalidDirectory
        }
        let directory = root.appendingPathComponent(item.directoryName, isDirectory: true)
        for location in [root, directory] {
            let details = try location.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard details.isDirectory == true, details.isSymbolicLink != true else { throw StageError.invalidDirectory }
        }
        let receipt = directory.appendingPathComponent("receipt.json")
        let bytes = directory.appendingPathComponent("original")
        for location in [receipt, bytes] {
            let details = try location.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard details.isRegularFile == true, details.isSymbolicLink != true else { throw StageError.invalidDirectory }
        }
        guard let size = try receipt.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4096,
            try JSONDecoder().decode(StagedResource.self, from: Data(contentsOf: receipt)) == item else {
            throw StageError.invalidSelection
        }
        return bytes
    }
}

#if canImport(CryptoKit)
public struct GoogleTransfer: TransferDriver {
    public let destination: TransferDestination
    private let api: GoogleDriveCreateIdentity
    private let originals: StagedOriginals
    private let auth: () async throws -> TransferAuthorization
    public init(destination: TransferDestination, api: GoogleDriveCreateIdentity, originals: StagedOriginals,
                authorize: @escaping () async throws -> TransferAuthorization) {
        self.destination = destination; self.api = api; self.originals = originals; self.auth = authorize
    }
    private func token() async throws -> String {
        guard destination.provider == .googleDrive else { throw TransferFailure.consentMismatch }
        return try await auth().token(for: destination)
    }
    public func reserve(_ item: StagedResource) async throws -> String { try await api.reserveID(accessToken: token()) }
    public func verify(_ id: String, _ item: StagedResource) async throws -> TransferStatus {
        do {
            let found = try await api.verifyExisting(reservedID: id, selectedFolderID: destination.folderID,
                expected: item, accessToken: token())
            return found ? .verified(receipt(id, item)) : .absent
        } catch GoogleDriveError.conflict { return .conflict }
    }
    public func create(_ id: String, _ item: StagedResource) async throws -> TransferStatus {
        do {
            try await api.uploadNewOriginal(bytes: originals.url(for: item), staged: item, reservedID: id,
                selectedFolderID: destination.folderID, accessToken: token())
            return .verified(receipt(id, item))
        } catch GoogleDriveError.conflict { return .conflict }
    }
    private func receipt(_ id: String, _ item: StagedResource) -> TransferReceipt {
        TransferReceipt(remoteID: id, destination: destination, sha256: item.sha256, byteCount: item.byteCount)
    }
}
#endif

public struct OneDriveTransfer: TransferDriver {
    public let destination: TransferDestination
    private let api: OneDriveAppFolder
    private let originals: StagedOriginals
    private let auth: () async throws -> TransferAuthorization
    private let remoteVerify: ((String, StagedResource) async throws -> TransferStatus)?
    public init(destination: TransferDestination, api: OneDriveAppFolder, originals: StagedOriginals,
                authorize: @escaping () async throws -> TransferAuthorization,
                verifyRemote: ((String, StagedResource) async throws -> TransferStatus)? = nil) {
        self.destination = destination; self.api = api; self.originals = originals; self.auth = authorize
        self.remoteVerify = verifyRemote
    }
    #if canImport(CryptoKit)
    public init(destination: TransferDestination, api: OneDriveAppFolder, originals: StagedOriginals,
                authorize: @escaping () async throws -> TransferAuthorization, readback: OneDriveReadback) {
        self.init(destination: destination, api: api, originals: originals, authorize: authorize) { _, item in
            try await readback.verify(item, destination: destination, authorization: authorize())
        }
    }
    #endif

    public func reserve(_ item: StagedResource) async throws -> String { item.objectKey }
    public func verify(_ id: String, _ item: StagedResource) async throws -> TransferStatus {
        guard destination.provider == .oneDrive, id == item.objectKey else { throw TransferFailure.consentMismatch }
        return try await remoteVerify?(id, item) ?? .uncertain
    }
    public func create(_ id: String, _ item: StagedResource) async throws -> TransferStatus {
        guard destination.provider == .oneDrive, id == item.objectKey else { throw TransferFailure.consentMismatch }
        let token = try await auth().token(for: destination)
        do {
            _ = try await api.uploadNewOriginal(bytes: originals.url(for: item), staged: item,
                accessToken: token, selectedFolderID: destination.folderID)
        } catch OneDriveError.conflict {
            let found = try await verify(id, item)
            if case .absent = found { return .conflict }
            return found
        }
        let found = try await verify(id, item)
        if case .absent = found { return .uncertain }
        return found
    }
}
