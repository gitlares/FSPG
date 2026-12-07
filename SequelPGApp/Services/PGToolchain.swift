import Foundation
import OSLog

/// A PostgreSQL client binary the app shells out to.
enum PGTool: String, Sendable {
    case pgDump = "pg_dump"
    case psql
}

/// Resolves configured, bundled and external PostgreSQL client tools, in that order.
/// The bundled helpers are versioned so clone can use a client compatible with
/// both servers. Individually installed tools remain available for custom setups.
enum PGToolchain {
    static let configuredDirectoryKey = "com.sequelpg.pgToolsDirectory"

    /// User-chosen directory containing the client binaries, or `nil` to rely
    /// on auto-detection. Persisted in `UserDefaults`.
    static var configuredDirectory: String? {
        get {
            let value = TestingHooks.userDefaults.string(forKey: configuredDirectoryKey)?
                .trimmingCharacters(in: .whitespaces)
            return (value?.isEmpty ?? true) ? nil : value
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespaces)
            if let trimmed, !trimmed.isEmpty {
                TestingHooks.userDefaults.set(trimmed, forKey: configuredDirectoryKey)
            } else {
                TestingHooks.userDefaults.removeObject(forKey: configuredDirectoryKey)
            }
        }
    }

    /// Candidate `bin` directories in priority order, configured one first.
    static func searchDirectories() -> [String] {
        var dirs: [String] = []

        if let configured = configuredDirectory {
            dirs.append((configured as NSString).expandingTildeInPath)
        }

        // Homebrew default prefixes.
        dirs.append("/opt/homebrew/bin") // Apple Silicon
        dirs.append("/usr/local/bin") // Intel / older installs

        // `libpq` is the client-only keg the app recommends (`brew install
        // libpq`). Being keg-only, it is never symlinked into <prefix>/bin, so
        // include its well-known location for both prefixes unconditionally.
        dirs.append("/opt/homebrew/opt/libpq/bin")
        dirs.append("/usr/local/opt/libpq/bin")

        // A full `postgresql@N` keg also ships the client tools but likewise
        // isn't linked into <prefix>/bin; discover installed ones, newest first.
        dirs += homebrewPostgresKegBinDirectories()

        // Postgres.app keeps each major version under Versions/<n>/bin; prefer
        // the highest version number, with the "latest" symlink as a fallback.
        dirs += versionedBinDirectories(
            base: "/Applications/Postgres.app/Contents/Versions",
            fallbackSymlink: "latest"
        )

        // EDB / BigSQL installer layout: /Library/PostgreSQL/<n>/bin.
        dirs += versionedBinDirectories(base: "/Library/PostgreSQL", fallbackSymlink: nil)

        // Anything already on the inherited PATH.
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs += path.split(separator: ":").map(String.init)
        }

        // De-duplicate while preserving order.
        var seen = Set<String>()
        return dirs.filter { seen.insert($0).inserted }
    }

    private static let bundledMajors = Array(15...19)

    private static func paths(for tool: PGTool, preferred: Int? = nil) -> [String] {
        let dirs = searchDirectories()
        let configured = configuredDirectory.map { ($0 as NSString).expandingTildeInPath }
        var paths = configured.map { [$0 + "/" + tool.rawValue] } ?? []
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
        let majors = bundledMajors.filter { $0 == preferred } + bundledMajors.reversed().filter { $0 != preferred }
        paths += majors.map { helpers.appendingPathComponent("\(tool.rawValue)-\($0)").path }
        paths += dirs.filter { $0 != configured }.map { $0 + "/" + tool.rawValue }
        return paths.filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func locate(_ tool: PGTool) -> String? { paths(for: tool).first }

    static func cloneTools(source: Int, destination: Int) throws -> (dump: String, psql: String) {
        guard source <= destination else {
            throw DatabaseCloneError(message: "The destination must be PostgreSQL \(source) or newer.")
        }
        for dump in paths(for: .pgDump, preferred: source) {
            guard let major = majorVersion(at: dump), (source...destination).contains(major) else { continue }
            // Restore with the matching client so it understands the dump's psql commands.
            if let psql = paths(for: .psql, preferred: major).first(where: { majorVersion(at: $0) == major }) {
                return (dump, psql)
            }
        }
        throw DatabaseCloneError(message: "Cloning PostgreSQL \(source) to \(destination) requires compatible pg_dump and psql tools. Check Settings → Tools.")
    }

    private static func majorVersion(at path: String) -> Int? {
        guard let output = version(at: path), let suffix = output.range(of: "(PostgreSQL) ") else { return nil }
        return Int(output[suffix.upperBound...].prefix(while: { $0.isNumber }))
    }

    static func version(of tool: PGTool) -> String? { locate(tool).flatMap(version(at:)) }

    private static func version(at path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            Log.app.error("Failed to probe client version: \(error.localizedDescription)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (output?.isEmpty ?? true) ? nil : output
    }

    // MARK: - Private

    /// Bin directories of any keg-only `postgresql` / `postgresql@N` formulae
    /// found under each Homebrew prefix's `opt`, sorted newest major first.
    private static func homebrewPostgresKegBinDirectories() -> [String] {
        let fm = FileManager.default
        var result: [String] = []

        for prefix in ["/opt/homebrew", "/usr/local"] {
            let optDir = "\(prefix)/opt"
            guard let entries = try? fm.contentsOfDirectory(atPath: optDir) else { continue }
            let kegs = entries
                .filter { $0 == "postgresql" || $0.hasPrefix("postgresql@") }
                .sorted { postgresMajor($0) > postgresMajor($1) }
            result += kegs.map { "\(optDir)/\($0)/bin" }
        }
        return result
    }

    /// Major version encoded in a `postgresql@N` keg name; unversioned
    /// `postgresql` sorts first as it tracks the current release.
    private static func postgresMajor(_ formula: String) -> Int {
        guard let at = formula.firstIndex(of: "@") else { return .max }
        return Int(formula[formula.index(after: at)...]) ?? 0
    }

    /// Returns `<base>/<version>/bin` directories sorted newest-version first,
    /// optionally appending `<base>/<fallbackSymlink>/bin`.
    private static func versionedBinDirectories(base: String, fallbackSymlink: String?) -> [String] {
        let fm = FileManager.default
        var result: [String] = []

        if let entries = try? fm.contentsOfDirectory(atPath: base) {
            // Numeric-aware descending sort so "16" beats "9" and "10".
            let versions = entries
                .filter { Int($0) != nil }
                .sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }
            for version in versions {
                result.append("\(base)/\(version)/bin")
            }
        }

        if let fallbackSymlink {
            result.append("\(base)/\(fallbackSymlink)/bin")
        }
        return result
    }
}
