import Foundation

/// The actual route determines queue eligibility, independently of notice wording.
public enum DeliveryConfirmation: Equatable, Sendable {
    case opened(String)
    case copied
    case openedForPaste(String)
    case fallbackCopy(String)
    case failed(String)

    public var delivery: Delivery? {
        switch self {
        case .opened: return .terminal
        case .copied, .openedForPaste, .fallbackCopy: return .copy
        case .failed: return nil
        }
    }
}

public struct CheckoutDelivery: Equatable, Sendable {
    public let cwd: String
    public let confirmation: DeliveryConfirmation
}

public struct HandoffCoordinationResult: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Every review in the request already had a dispatch record.
        case alreadyHandedOff
        /// Every batch was delivered and every delivered review was recorded.
        case delivered
        /// Some batches were delivered (and recorded); the rest stay unsent.
        case partial
        /// No batch was delivered; nothing was recorded.
        case failed
        /// Delivery happened but the dispatch log could not be saved, so the
        /// reviews still look unsent and may be handed off again.
        case deliveredButUnrecorded
    }

    public let status: Status
    /// Reviews whose batch was confirmed delivered, in batch order.
    public let deliveredPaths: [String]
    /// Subset of `deliveredPaths` that made it into the saved dispatch log.
    public let recordedPaths: [String]
    /// Reviews whose batch was not delivered.
    public let failedPaths: [String]
    /// One confirmation per batch, in batch order.
    public let checkouts: [CheckoutDelivery]
    /// The dispatch log as it now stands on disk (the saved log on success,
    /// otherwise the log that was passed in).
    public let log: DispatchLog
}

/// The handoff state machine validates checkout identity before delivery. Its
/// validation, delivery and persistence seams allow isolated tests. The caller
/// holds the shared consolidation lock across the whole call:
///
///     filter unsent -> build batches -> deliver -> record only confirmed
///
/// A dispatch record is written only for a batch whose delivery was confirmed,
/// and only after delivery — never as a reservation beforehand.
public enum HandoffCoordinator {
    public static func run(reviews: [Review],
                           existing: DispatchLog,
                           backendID: String,
                           prefix: String,
                           implementedDir: String,
                           now: Date,
                           again: Bool = false,
                           validate: (Review) -> String? = CheckoutValidation.failure(for:),
                           deliver: ([HandoffBatch]) async -> [DeliveryConfirmation],
                           save: (DispatchLog) throws -> Void) async -> HandoffCoordinationResult {
        // A copied command may never have been pasted, so it counts as unsent,
        // matching the menu's waiting count.
        let unsent = reviews.filter { again || existing.records[$0.url.path]?.isWithAgent != true }
        guard !unsent.isEmpty else {
            return HandoffCoordinationResult(status: .alreadyHandedOff, deliveredPaths: [],
                                             recordedPaths: [], failedPaths: [],
                                             checkouts: [], log: existing)
        }

        let batches = HandoffCommand.perWorktree(reviews: unsent, prefix: prefix, implementedDir: implementedDir)
        var unavailable: [String: String] = [:]
        for review in unsent {
            if let reason = validate(review) { unavailable[review.resolvedCwd()] = reason }
        }
        // Fail the whole request before delivery so a project handoff cannot
        // quietly apply just the subset whose checkout happened to survive.
        guard unavailable.isEmpty else {
            let checkouts = batches.map {
                CheckoutDelivery(cwd: $0.cwd, confirmation: .failed(unavailable[$0.cwd] ?? "Another checkout needs attention"))
            }
            return HandoffCoordinationResult(status: .failed, deliveredPaths: [], recordedPaths: [],
                failedPaths: unsent.map { $0.url.path }, checkouts: checkouts, log: existing)
        }
        var confirmations = await deliver(batches)
        // A delivery that reports on fewer batches than it was given has not
        // confirmed the rest; treat them as failed rather than assume.
        while confirmations.count < batches.count {
            confirmations.append(.failed("No delivery result"))
        }
        confirmations = Array(confirmations.prefix(batches.count))

        let checkouts = zip(batches, confirmations).map { CheckoutDelivery(cwd: $0.cwd, confirmation: $1) }
        var delivered: [String] = []
        var failed: [String] = []
        for (batch, confirmation) in zip(batches, confirmations) {
            if confirmation.delivery != nil { delivered.append(contentsOf: batch.reviewPaths) }
            else { failed.append(contentsOf: batch.reviewPaths) }
        }

        guard !delivered.isEmpty else {
            return HandoffCoordinationResult(status: .failed, deliveredPaths: [],
                                             recordedPaths: [], failedPaths: failed,
                                             checkouts: checkouts, log: existing)
        }

        var updated = existing
        for (batch, confirmation) in zip(batches, confirmations) {
            guard let method = confirmation.delivery else { continue }
            for path in batch.reviewPaths {
                updated.add(path: path, backendID: backendID, at: now, delivery: method.rawValue)
            }
        }
        do {
            try save(updated)
        } catch {
            return HandoffCoordinationResult(status: .deliveredButUnrecorded, deliveredPaths: delivered,
                                             recordedPaths: [], failedPaths: failed,
                                             checkouts: checkouts, log: existing)
        }
        return HandoffCoordinationResult(status: failed.isEmpty ? .delivered : .partial,
                                         deliveredPaths: delivered, recordedPaths: delivered,
                                         failedPaths: failed, checkouts: checkouts,
                                         log: updated)
    }
}
