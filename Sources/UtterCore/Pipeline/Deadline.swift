import Foundation

/// Runs `operation` and throws `GroqError.timeout` after `seconds`, cancelling it.
public func withDeadline<T: Sendable>(_ seconds: TimeInterval,
                                      _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw GroqError.timeout
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw GroqError.cancelled }
        return first
    }
}
