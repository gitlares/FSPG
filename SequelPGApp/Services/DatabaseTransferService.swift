import Foundation
import OSLog

/// Spawns `pg_dump` / `psql` child processes to export and import databases.
///
/// Peer to `SSHTunnelService`: the sole component that launches the PostgreSQL
/// client binaries. Output is streamed line-by-line so the UI can show live
/// progress, and the running process can be cancelled. One instance drives a
/// single operation at a time; the view models create a fresh instance per run.
actor DatabaseTransferService {
    private var process: Process?
    private var isCloning = false
    private var cloneCancelled = false

    /// Terminates the running child process, if any. Safe to call repeatedly.
    func cancel() {
        cloneCancelled = true
        guard let process, process.isRunning else { return }
        process.terminate()
        Log.app.info("Database transfer cancelled (PID \(process.processIdentifier))")
    }

    /// Exports the connected database with `pg_dump`. The returned stream emits
    /// each line of tool output, finishes on success, and throws
    /// `AppError.exportFailed` on a non-zero exit.
    func export(
        options: ExportOptions,
        connection: PGToolConnection,
        password: String?,
        toolPath: String,
        outputPath: String
    ) -> AsyncThrowingStream<String, Error> {
        let arguments = options.arguments(connection: connection, outputPath: outputPath)
        return run(
            toolPath: toolPath,
            arguments: arguments,
            password: password,
            sslMode: connection.pgSSLMode,
            sslRootCert: connection.sslRootCertPath,
            hostAddress: connection.hostAddress,
            label: "pg_dump",
            makeError: { .exportFailed($0) }
        )
    }

    /// Imports a `.sql` file into the connected database with `psql`. Streams
    /// output, finishes on success, and throws `AppError.importFailed` on a
    /// non-zero exit.
    func runImport(
        options: ImportOptions,
        connection: PGToolConnection,
        password: String?,
        toolPath: String,
        inputPath: String
    ) -> AsyncThrowingStream<String, Error> {
        // pg_dump 17+ writes `SET transaction_timeout = 0;`, which servers
        // before 17 reject — fatal under ON_ERROR_STOP. Such scripts are fed
        // through stdin with that line guarded by the server version.
        let rewrite = Self.compatibilityRewrite(ofScriptAt: inputPath)
        let arguments = options.arguments(connection: connection, inputPath: rewrite == nil ? inputPath : "-")
        return run(
            toolPath: toolPath,
            arguments: arguments,
            password: password,
            sslMode: connection.pgSSLMode,
            sslRootCert: connection.sslRootCertPath,
            hostAddress: connection.hostAddress,
            label: "psql",
            makeError: { .importFailed($0) },
            stdin: rewrite.map { (head: $0.head, file: inputPath, offset: $0.consumed) }
        )
    }

    /// Clones to a new database using independent connections for both endpoints.
    /// The dump file is private to this run and is removed after both tools stop.
    func clone(
        _ request: DatabaseCloneRequest,
        progress: @escaping @MainActor @Sendable (DatabaseCloneProgress) async -> Void
    ) async throws {
        guard !isCloning else { throw DatabaseCloneError(message: "A database copy is already running.") }
        isCloning = true
        defer {
            isCloning = false
            cloneCancelled = false
        }
        try checkCloneCancellation()

        guard !request.newDatabase.isEmpty, !request.newDatabase.utf8.contains(0) else {
            throw DatabaseCloneError(message: "Enter a name for the new database.")
        }
        guard let dump = PGToolchain.locate(.pgDump) else {
            throw DatabaseCloneError(message: "pg_dump is required. Set the PostgreSQL client tools directory in Settings.")
        }
        guard let psql = PGToolchain.locate(.psql) else {
            throw DatabaseCloneError(message: "psql is required. Set the PostgreSQL client tools directory in Settings.")
        }
        let files = FileManager.default

        let source = DatabaseClient()
        let destination = DatabaseClient()
        let temporary = files.temporaryDirectory.appending(path: "sequelpg-clone-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: temporary) }
        let script = temporary.appending(path: "database.sql").path
        var created = false

        do {
            await progress(.connecting)
            try await connect(source, using: request.source)
            try checkCloneCancellation()
            try await connect(destination, using: request.destination)
            let sourceInfo = try await source.runQuery(Self.cloneSourceInfo, maxRows: 1)
            let name = quoteLiteral(.text(request.newDatabase))
            let destinationInfo = try await destination.runQuery("""
                SELECT current_setting('server_version_num'),
                       (octet_length(\(name)) <= current_setting('max_identifier_length')::int)::text,
                       EXISTS (SELECT 1 FROM pg_catalog.pg_database WHERE datname::text = \(name))::text
                """, maxRows: 1)
            guard let info = sourceInfo.rows.first, let target = destinationInfo.rows.first,
                  let sourceVersion = Int(info[0].displayString), let destinationVersion = Int(target[0].displayString)
            else { throw DatabaseCloneError(message: "Could not read both PostgreSQL server versions.") }
            guard destinationVersion / 10000 >= sourceVersion / 10000 else {
                throw DatabaseCloneError(message: "Choose a destination running the same PostgreSQL major version as the source or a newer version.")
            }
            guard target[1].displayString == "true" else {
                throw DatabaseCloneError(message: "The name exceeds the destination's database identifier limit.")
            }
            guard target[2].displayString == "false" else {
                throw DatabaseCloneError(message: "That database already exists on the destination. Enter a new name.")
            }
            let sourceConnection = try await toolConnection(for: source, profile: request.source.profile)
            var destinationConnection = try await toolConnection(for: destination, profile: request.destination.profile)
            destinationConnection.database = request.newDatabase
            let createSQL = try Self.createCloneSQL(name: request.newDatabase, sourceInfo: info, destinationVersion: destinationVersion)
            try checkCloneCancellation()

            await progress(.exporting)
            try checkCloneCancellation()
            var options = ExportOptions()
            options.noOwner = !request.preserveAccess
            options.noPrivileges = !request.preserveAccess
            options.noTablespaces = true
            options.noReplication = true
            let exporting = export(options: options, connection: sourceConnection, password: request.source.password,
                                   toolPath: dump, outputPath: script)
            for try await line in exporting { await progress(.line(line)) }
            try checkCloneCancellation()

            await progress(.creating)
            try checkCloneCancellation()
            // CREATE DATABASE fails on existing names, including names created while the dump was running.
            _ = try await destination.runQuery(createSQL, maxRows: 0, timeout: 60)
            created = true
            try checkCloneCancellation()

            await progress(.restoring)
            try checkCloneCancellation()
            let restoring = runImport(options: ImportOptions(), connection: destinationConnection,
                                      password: request.destination.password, toolPath: psql, inputPath: script)
            for try await line in restoring { await progress(.line(line)) }
            // A successful psql exit means COMMIT finished, even if Cancel raced with exit.
        } catch {
            await source.disconnect()
            await destination.disconnect()
            if created {
                let detail = cloneCancelled ? "The copy was cancelled." : error.localizedDescription
                throw DatabaseCloneError(message: "\(detail) The new database “\(request.newDatabase)” still exists. Check the destination before retrying.")
            }
            if cloneCancelled { throw CancellationError() }
            throw error
        }

        await source.disconnect()
        await destination.disconnect()
    }

    private func connect(_ client: DatabaseClient, using connection: CloneConnection) async throws {
        try await client.connect(profile: connection.profile, password: connection.password, sshPassword: connection.sshPassword)
    }

    private func checkCloneCancellation() throws {
        if cloneCancelled { throw CancellationError() }
    }

    private func toolConnection(for client: DatabaseClient, profile: ConnectionProfile) async throws -> PGToolConnection {
        guard let endpoint = await client.currentEndpoint() else { throw AppError.notConnected }
        let ssl = try await client.runQuery("SELECT ssl::text FROM pg_catalog.pg_stat_ssl WHERE pid = pg_backend_pid()", maxRows: 1)
        guard let encrypted = ssl.rows.first?.first?.displayString else { throw AppError.notConnected }
        let settings = profile.sslSettings
        let mode: SSLMode
        if encrypted == "false" {
            mode = .off
        } else if settings.mode == .verifyCa {
            mode = .verifyCa
        } else {
            mode = settings.verifiesCertificate ? .verifyFull : .require
        }
        let verifyHostThroughTunnel = profile.useSSHTunnel && mode == .verifyFull
        let rootCert = settings.verifiesCertificate && mode != .off
            ? (settings.rootCertificatePath ?? "/etc/ssl/cert.pem") : nil
        return PGToolConnection(
            host: verifyHostThroughTunnel ? profile.host : endpoint.host,
            port: endpoint.port,
            database: profile.database,
            username: profile.username,
            sslMode: mode,
            sslRootCertPath: rootCert,
            hostAddress: verifyHostThroughTunnel ? endpoint.host : nil
        )
    }

    private static let cloneSourceInfo = """
        SELECT current_setting('server_version_num'), pg_encoding_to_char(d.encoding), d.datcollate, d.datctype,
               coalesce(to_jsonb(d)->>'datlocprovider', 'c'),
               coalesce(to_jsonb(d)->>'datlocale', to_jsonb(d)->>'daticulocale', ''),
               coalesce(to_jsonb(d)->>'daticurules', '')
        FROM pg_catalog.pg_database d WHERE d.datname = current_database()
        """

    private static func createCloneSQL(name: String, sourceInfo: [CellValue], destinationVersion: Int) throws -> String {
        let values = sourceInfo.map(quoteLiteral)
        var sql = "CREATE DATABASE \(quoteIdent(name)) WITH TEMPLATE template0 ENCODING \(values[1]) LC_COLLATE \(values[2]) LC_CTYPE \(values[3])"
        switch sourceInfo[4].displayString {
        case "c":
            if destinationVersion >= 150000 { sql += " LOCALE_PROVIDER libc" }
        case "i":
            sql += " LOCALE_PROVIDER icu ICU_LOCALE \(values[5])"
            if !sourceInfo[6].displayString.isEmpty { sql += " ICU_RULES \(values[6])" }
        case "b":
            sql += " LOCALE_PROVIDER builtin BUILTIN_LOCALE \(values[5])"
        default:
            throw DatabaseCloneError(message: "The source uses an unsupported database locale provider.")
        }
        return sql
    }

    /// Size of the script head searched for the preamble.
    static let preambleScanLimit = 64 * 1024

    /// Replaces an unconditional `SET transaction_timeout = 0;` in the dump's
    /// preamble (the SET block before the first object) with a version check.
    /// Returns the rewritten head and how many bytes of the original it
    /// replaces, or `nil` when the script needs no change.
    static func compatibilityRewrite(ofScriptAt path: String) -> (head: Data, consumed: Int)? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: preambleScanLimit)
        return compatibilityRewrite(ofHead: head)
    }

    static func compatibilityRewrite(ofHead head: Data) -> (head: Data, consumed: Int)? {
        let target = Data("SET transaction_timeout = 0;".utf8)
        var lineStart = head.startIndex
        while lineStart < head.endIndex {
            guard let newline = head[lineStart...].firstIndex(of: UInt8(ascii: "\n")) else { return nil }
            var line = head[lineStart ..< newline]
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            if line.elementsEqual(target) {
                var rewritten = Data(head[head.startIndex ..< lineStart])
                // Plain SQL: newer dumps `\\restrict` psql meta-commands.
                rewritten.append(Data("""
                DO $sequelpg$ BEGIN IF pg_catalog.current_setting('server_version_num')::int >= 170000 \
                THEN PERFORM pg_catalog.set_config('transaction_timeout', '0', false); END IF; END $sequelpg$;

                """.utf8))
                return (rewritten, newline + 1 - head.startIndex)
            }
            // The preamble is comments, blank lines, SETs and set_config calls;
            // anything else means the line isn't there (or is user data).
            let text = String(decoding: line, as: UTF8.self)
            let isPreamble = text.isEmpty || text.hasPrefix("--") || text.hasPrefix("SET ")
                || text.hasPrefix("SELECT pg_catalog.set_config(") || text.hasPrefix("\\")
            guard isPreamble else { return nil }
            lineStart = newline + 1
        }
        return nil
    }

    // MARK: - Private

    private func run(
        toolPath: String,
        arguments: [String],
        password: String?,
        sslMode: String,
        sslRootCert: String?,
        hostAddress: String?,
        label: String,
        makeError: @escaping @Sendable (String) -> AppError,
        stdin: (head: Data, file: String, offset: Int)? = nil
    ) -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: toolPath)
        proc.arguments = arguments
        proc.qualityOfService = .userInitiated

        // Credentials and connection settings go through the environment, never
        // the argument vector (which is visible in `ps`).
        var environment = ProcessInfo.processInfo.environment
        // Drop any inherited PGPASSWORD so a value from the app's own parent
        // environment can't leak into the tool when this connection has none.
        environment.removeValue(forKey: "PGPASSWORD")
        if let password, !password.isEmpty {
            environment["PGPASSWORD"] = password
        }
        environment["PGSSLMODE"] = sslMode
        environment.removeValue(forKey: "PGSSLROOTCERT")
        if let sslRootCert { environment["PGSSLROOTCERT"] = sslRootCert }
        environment["PGHOSTADDR"] = hostAddress
        environment["PGCONNECT_TIMEOUT"] = "10"
        proc.environment = environment

        // pg_dump's progress (`--verbose`) and psql's diagnostics arrive on
        // stderr; psql command tags arrive on stdout. Merge both into one feed.
        let collector = OutputCollector(continuation: continuation)
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            collector.ingest(handle.availableData)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            collector.ingest(handle.availableData)
        }

        proc.terminationHandler = { process in
            // Detach the handlers so the pipes can be closed and drained.
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            collector.ingest(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            collector.ingest(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            collector.flush()

            if process.terminationStatus == 0 {
                continuation.finish()
            } else {
                let detail = collector.errorSummary().isEmpty
                    ? "\(label) exited with status \(process.terminationStatus)."
                    : collector.errorSummary()
                continuation.finish(throwing: makeError(detail))
            }
        }

        let inputPipe = stdin == nil ? nil : Pipe()
        if let inputPipe { proc.standardInput = inputPipe }

        do {
            try proc.run()
            process = proc
            if let inputPipe, let stdin {
                Self.feed(inputPipe.fileHandleForWriting, head: stdin.head, file: stdin.file, offset: stdin.offset)
            }
            Log.app.info("\(label, privacy: .public) started (PID \(proc.processIdentifier))")
        } catch {
            continuation.finish(throwing: makeError("Failed to launch \(label): \(error.localizedDescription)"))
        }

        return stream
    }
}

extension DatabaseTransferService {
    /// Streams `head` followed by `file` from `offset` into the child's stdin
    /// on a background thread. Stops quietly when the child exits (EPIPE).
    fileprivate static func feed(_ writer: FileHandle, head: Data, file: String, offset: Int) {
        let fd = writer.fileDescriptor
        // A write to a closed pipe must fail with EPIPE, not kill the app.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        Thread.detachNewThread {
            defer { try? writer.close() }
            guard writeAll(head, to: fd), let reader = FileHandle(forReadingAtPath: file) else { return }
            defer { try? reader.close() }
            do {
                try reader.seek(toOffset: UInt64(offset))
                while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                    guard writeAll(chunk, to: fd) else { return }
                }
            } catch {
                Log.app.error("Import input failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            guard var pointer = buffer.baseAddress else { return true }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(fd, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                pointer += written
                remaining -= written
            }
            return true
        }
    }
}

/// Buffers raw pipe data, splits it into lines, forwards each line to the
/// stream, and retains a bounded tail for the failure message. `readabilityHandler`
/// fires on arbitrary threads and both pipes share one instance, so access is
/// serialized with a lock.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var tail: [String] = []
    private let continuation: AsyncThrowingStream<String, Error>.Continuation

    /// Cap on retained trailing lines used to build the error summary.
    private let maxTailLines = 40
    private let newline = UInt8(ascii: "\n")

    init(continuation: AsyncThrowingStream<String, Error>.Continuation) {
        self.continuation = continuation
    }

    func ingest(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        buffer.append(data)
        let lines = drainCompleteLinesLocked()
        lock.unlock()
        // Yield outside the lock: continuation.yield() can apply back-pressure,
        // and blocking here while holding the lock would stall the other pipe's
        // readabilityHandler and could fill the kernel pipe buffer.
        yield(lines)
    }

    /// Emits any trailing bytes that weren't newline-terminated.
    func flush() {
        lock.lock()
        let remaining = buffer
        buffer.removeAll()
        lock.unlock()
        if let line = Self.normalize(remaining) { yield([line]) }
    }

    func errorSummary() -> String {
        lock.lock()
        defer { lock.unlock() }
        return tail.joined(separator: "\n")
    }

    /// Splits complete (newline-terminated) lines out of `buffer`. Caller holds `lock`.
    private func drainCompleteLinesLocked() -> [String] {
        var lines: [String] = []
        while let index = buffer.firstIndex(of: newline) {
            let lineData = buffer[buffer.startIndex ..< index]
            buffer.removeSubrange(buffer.startIndex ... index)
            if let line = Self.normalize(lineData) { lines.append(line) }
        }
        return lines
    }

    private func yield(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        lock.lock()
        tail.append(contentsOf: lines)
        if tail.count > maxTailLines { tail.removeFirst(tail.count - maxTailLines) }
        lock.unlock()
        for line in lines { continuation.yield(line) }
    }

    private static func normalize(_ data: Data) -> String? {
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }
}
