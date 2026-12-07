import Foundation
import NIOCore
import OSLog
import PostgresNIO

/// Operations on a connection already leased from the pool.
enum PostgresSession {
    static func withTransaction<Result>(
        on connection: PostgresConnection, begin: PostgresQuery, operation: () async throws -> Result
    ) async throws -> Result {
        let logger = connection.logger
        do {
            try await connection.query(begin, logger: logger)
            let result = try await operation()
            try Task.checkCancellation()
            // Once COMMIT starts, wait for its outcome even if the UI requests cancellation.
            try await Task.detached {
                let rows = try await connection.query("COMMIT", logger: logger)
                for try await _ in rows {}
            }.value
            return result
        } catch {
            if !connection.isClosed, !(await runCleanup("ROLLBACK", on: connection)) {
                try? await connection.close()
            }
            throw error
        }
    }

    /// Runs a cleanup statement even when the calling task is cancelled: the
    /// future-based query is not cancellation-aware. Returns whether it worked.
    static func runCleanup(_ sql: String, on connection: PostgresConnection) async -> Bool {
        let future: EventLoopFuture<PostgresQueryResult> = connection.query(
            PostgresQuery(unsafeSQL: sql),
            logger: connection.logger
        )
        do {
            _ = try await result(of: future, unlessClosed: connection)
            return true
        } catch {
            Log.db.error("\(sql, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// The server closed the connection while a statement was running.
    struct ConnectionClosed: Error {}

    /// Awaits `future`, or fails with `ConnectionClosed` when the connection
    /// closes first: the driver doesn't always complete a query that was in
    /// flight (or sent) when the server dropped the connection.
    static func result<T>(
        of future: EventLoopFuture<T>,
        unlessClosed connection: PostgresConnection
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let resume = ResumeOnce(continuation)
            future.whenComplete { resume($0) }
            connection.closeFuture.whenComplete { _ in resume(.failure(ConnectionClosed())) }
        }
    }

    /// Resumes a continuation from whichever event comes first.
    private final class ResumeOnce<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?

        init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

        func callAsFunction(_ result: Result<T, Error>) {
            let pending: CheckedContinuation<T, Error>? = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            pending?.resume(with: result)
        }
    }

    static func firstString(_ rows: PostgresRowSequence) async throws -> String? {
        for try await row in rows {
            if let (value,) = try? row.decode(String.self) {
                return value
            }
        }
        return nil
    }
}
