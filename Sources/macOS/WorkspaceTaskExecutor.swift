import Foundation

/// External task delivery is opt-in at composition time. It has no access to
/// workspace AI requests, and each executor owns its destination and receipt types.
protocol WorkspaceTaskExecutor<Destination, Receipt>: Sendable {
    associatedtype Destination: Sendable
    associatedtype Receipt: Sendable

    func choices(search: String) throws -> [Destination]
    /// Cancellation is safe only before delivery. After sending, reconcile the
    /// receipt even if the connection has since been disabled.
    func submit(_ original: Receipt, prompt: String) throws -> Receipt
    func check(_ receipts: [UUID: Receipt]) throws -> [UUID: Receipt]
}
