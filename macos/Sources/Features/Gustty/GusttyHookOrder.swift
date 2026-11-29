import Foundation

/// Independent tool hooks may arrive in either order. Remember each tool's
/// latest event and the boundaries that resolve waits, rather than rejecting a
/// report just because an unrelated tool reached the app first.
struct GusttyHookOrder {
    let turnStartedAt: TimeInterval
    private(set) var batchEndedAt: TimeInterval = 0
    private var permissionEventAt: TimeInterval = 0
    private var tools: [String: TimeInterval] = [:]

    init(turnStartedAt: TimeInterval = 0) { self.turnStartedAt = turnStartedAt }

    mutating func acceptTool(_ id: String, at time: TimeInterval, now: TimeInterval) -> Bool {
        guard time > max(turnStartedAt, batchEndedAt), time > tools[id, default: 0] else { return false }
        // Older reports already fail the reducers' 30-second freshness check.
        tools = tools.filter { now - $0.value < 30 }
        tools[id] = time
        return true
    }

    mutating func acceptPermission(at time: TimeInterval) -> Bool {
        guard time > max(turnStartedAt, permissionEventAt) else { return false }
        permissionEventAt = time
        return true
    }

    mutating func endBatch(at time: TimeInterval) -> Bool {
        guard time > max(turnStartedAt, batchEndedAt) else { return false }
        batchEndedAt = time
        tools = tools.filter { $0.value > time }
        return true
    }
}
