import Foundation

public struct TransferDestination: Codable, Equatable {
    public enum Provider: String, Codable { case oneDrive, googleDrive }
    public let provider: Provider
    public let accountID: String
    public let folderID: String
    public init(provider: Provider, accountID: String, folderID: String) {
        self.provider = provider; self.accountID = accountID; self.folderID = folderID
    }
}

public struct TransferPlan: Codable, Equatable {
    public let id: UUID
    public let destination: TransferDestination
    public let originals: [StagedResource]
    public init(destination: TransferDestination, originals: [StagedResource]) {
        id = UUID(); self.destination = destination; self.originals = originals
    }
}

public struct TransferReceipt: Codable, Equatable {
    public let remoteID: String
    public let destination: TransferDestination
    public let sha256: String
    public let byteCount: Int
    public init(remoteID: String, destination: TransferDestination, sha256: String, byteCount: Int) {
        self.remoteID = remoteID; self.destination = destination; self.sha256 = sha256; self.byteCount = byteCount
    }
}

public enum TransferStatus { case verified(TransferReceipt), absent, uncertain, conflict }

public protocol TransferDriver {
    var destination: TransferDestination { get }
    func reserve(_ file: StagedResource) async throws -> String
    func verify(_ id: String, _ file: StagedResource) async throws -> TransferStatus
    func create(_ id: String, _ file: StagedResource) async throws -> TransferStatus
}

public enum TransferFailure: Error, Equatable { case invalidPlan, consentMismatch, busy, invalidJournal, invalidReceipt }

public struct TransferCheckpoint: Codable, Equatable {
    public enum State: String, Codable { case planned, reserved, checking, verified, conflict }
    public let objectKey: String
    public var state: State = .planned
    public var reservation: String?
    public var receipt: TransferReceipt?
}

public actor TransferJournal {
    private struct Record: Codable {
        let version: Int
        let plan: TransferPlan
        var approved: Bool
        var steps: [TransferCheckpoint]
    }
    private let path: URL
    private var record: Record
    private var running = false

    /// Use only an app-owned directory, with one coordinator per manifest. Interprocess arbitration is a UI responsibility.
    public init(plan: TransferPlan, directory: URL) throws {
        guard directory.isFileURL, (1...1000).contains(plan.originals.count),
              Self.safeID(plan.destination.accountID), Self.safeID(plan.destination.folderID),
              Set(plan.originals.map(\.objectKey)).count == plan.originals.count,
              plan.originals.allSatisfy({
                  $0.byteCount > 0 && Self.safeID($0.directoryName) &&
                  CopyPlanner.decide(CopyCandidate(objectKey: $0.objectKey, sha256: $0.sha256), existing: nil) == .create
              }) else { throw TransferFailure.invalidPlan }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        guard info.isDirectory == true, info.isSymbolicLink != true, mode?.intValue == 0o700 else {
            throw TransferFailure.invalidJournal
        }
        let target = directory.appendingPathComponent(plan.id.uuidString + ".json")
        path = target
        if FileManager.default.fileExists(atPath: target.path) {
            let attributes = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  (attributes.fileSize ?? Int.max) < 2 * 1024 * 1024,
                  let decoded = try? JSONDecoder().decode(Record.self, from: Data(contentsOf: target)),
                  decoded.version == 1, decoded.plan == plan,
                  decoded.steps.map(\.objectKey) == plan.originals.map(\.objectKey),
                  zip(decoded.steps, plan.originals).allSatisfy({ entry, item in
                      switch entry.state {
                      case .planned: return entry.reservation == nil && entry.receipt == nil
                      case .reserved, .checking, .conflict:
                          return entry.reservation.map(Self.safeID) == true && entry.receipt == nil
                      case .verified:
                          guard let receipt = entry.receipt else { return false }
                          return entry.reservation.map(Self.safeID) == true && Self.matches(receipt, item, plan.destination)
                      }
                  }) else { throw TransferFailure.invalidJournal }
            record = decoded
        } else {
            let initial = Record(version: 1, plan: plan, approved: false,
                steps: plan.originals.map { TransferCheckpoint(objectKey: $0.objectKey) })
            try Self.persist(initial, target)
            record = initial
        }
    }

    public func checkpoints() -> [TransferCheckpoint] { record.steps }

    #if canImport(CryptoKit)
    /// Reports only proven results from this journal. It does not request permission, stage or upload.
    public func albumReceipt(for inventory: AlbumCopyInventory, unavailableKeys: Set<String> = []) throws -> AlbumCopyReceipt {
        try AlbumCopyReceipt.summarize(inventory: inventory, checkpoints: record.steps, unavailableKeys: unavailableKeys)
    }
    #endif


    /// UI must explicitly display and collect consent for this exact plan/account/folder first.
    public func approve(exact plan: TransferPlan) throws {
        guard !running else { throw TransferFailure.busy }
        guard record.plan == plan else { throw TransferFailure.consentMismatch }
        var next = record
        next.approved = true
        try save(next)
    }

    public func run(exact plan: TransferPlan, driver: any TransferDriver) async throws -> [TransferCheckpoint] {
        guard !running else { throw TransferFailure.busy }
        guard record.approved, record.plan == plan, driver.destination == plan.destination else {
            throw TransferFailure.consentMismatch
        }
        running = true
        defer { running = false }
        for (index, item) in plan.originals.enumerated() {
            var entry = record.steps[index]
            if entry.state == .verified || entry.state == .conflict { continue }
            if entry.state == .planned {
                let id = try await driver.reserve(item)
                guard Self.safeID(id) else { throw TransferFailure.invalidReceipt }
                entry.reservation = id; entry.state = .reserved
                try saveStep(entry, at: index)
            }
            guard let id = entry.reservation else { throw TransferFailure.invalidJournal }
            if entry.state == .checking {
                let found = try await driver.verify(id, item)
                if case .absent = found {
                    // Absence must be authoritative. A retry still uses create-only semantics and the same identity.
                } else {
                    try outcome(found, entry, item, index)
                    continue
                }
            }
            entry.state = .checking
            try saveStep(entry, at: index)
            try outcome(await driver.create(id, item), entry, item, index)
        }
        return record.steps
    }

    private func outcome(_ result: TransferStatus, _ old: TransferCheckpoint, _ file: StagedResource, _ i: Int) throws {
        var entry = old
        switch result {
        case .verified(let receipt):
            guard Self.matches(receipt, file, record.plan.destination) else { throw TransferFailure.invalidReceipt }
            entry.state = .verified; entry.receipt = receipt
        case .conflict: entry.state = .conflict
        case .uncertain, .absent: entry.state = .checking
        }
        try saveStep(entry, at: i)
    }

    private func saveStep(_ step: TransferCheckpoint, at index: Int) throws {
        var next = record
        next.steps[index] = step
        try save(next)
    }

    private func save(_ next: Record) throws {
        try Self.persist(next, path)
        record = next
    }

    private static func persist(_ record: Record, _ path: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(record).write(to: path, options: .atomic)
    }

    private static func matches(_ receipt: TransferReceipt, _ item: StagedResource, _ target: TransferDestination) -> Bool {
        safeID(receipt.remoteID) && receipt.destination == target &&
            receipt.sha256 == item.sha256 && receipt.byteCount == item.byteCount
    }

    private static func safeID(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 256 && s.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [33, 45, 95].contains($0)
        }
    }
}
