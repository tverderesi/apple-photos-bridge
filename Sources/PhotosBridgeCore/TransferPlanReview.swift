import Foundation

/// Local review data for a staged copy plan. Constructing it does not open a
/// journal, read a file, contact a provider, or grant consent.
public struct TransferPlanReview: Equatable, Encodable {
    public struct Resource: Equatable, Encodable {
        public let objectKey: String
        public let byteCount: Int
        public let sha256: String
    }

    let exactPlan: TransferPlan

    // Serialize the local projection, not the spool directories or an approval.
    private enum CodingKeys: String, CodingKey { case planID, destination, resources, totalBytes }

    public let planID: UUID
    public let destination: TransferDestination
    public let resources: [Resource]
    public let totalBytes: Int

    public init(plan: TransferPlan) throws {
        self.totalBytes = try TransferPlanValidation.totalBytes(of: plan)
        self.exactPlan = plan
        self.planID = plan.id
        self.destination = plan.destination
        self.resources = plan.originals.map { Resource(objectKey: $0.objectKey, byteCount: $0.byteCount, sha256: $0.sha256) }
    }
}

enum TransferPlanValidation {
    static func totalBytes(of plan: TransferPlan) throws -> Int {
        guard (1...1000).contains(plan.originals.count),
              safeID(plan.destination.accountID), safeID(plan.destination.folderID),
              Set(plan.originals.map(\.objectKey)).count == plan.originals.count else {
            throw TransferFailure.invalidPlan
        }
        var total = 0
        for resource in plan.originals {
            guard resource.byteCount > 0, safeID(resource.directoryName),
                  CopyPlanner.decide(CopyCandidate(objectKey: resource.objectKey, sha256: resource.sha256),
                                     existing: nil) == .create else { throw TransferFailure.invalidPlan }
            let (next, overflow) = total.addingReportingOverflow(resource.byteCount)
            guard !overflow else { throw TransferFailure.invalidPlan }
            total = next
        }
        return total
    }

    static func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [33, 45, 95].contains($0)
        }
    }
}
