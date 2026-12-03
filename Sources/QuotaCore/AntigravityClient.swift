import Foundation
import Darwin

/// Runs short-lived `agy usage --json` commands without starting a conversation.
public enum AntigravityClient {
    public static let minimumVersion = (1, 5, 22)

    private struct ActiveProcess {
        var pid: pid_t?
        let workDir: URL
        var terminated = false
    }

    public final class RunGate: @unchecked Sendable {
        public static let shared = RunGate()
        private let lock = NSLock()
        private var closed = false
        private var entries: [UUID: ActiveProcess] = [:]

        public init() {}

        public func reopen() {
            lock.lock()
            closed = false
            lock.unlock()
        }

        func register(workDir: URL) -> UUID? {
            let id = UUID()
            lock.lock()
            defer { lock.unlock() }
            guard !closed else { return nil }
            entries[id] = ActiveProcess(pid: nil, workDir: workDir)
            return id
        }

        func spawn(for id: UUID, body: () -> (Int32, pid_t)) -> (Int32, pid_t)? {
            lock.lock()
            defer { lock.unlock() }
            guard !closed, var entry = entries[id], !entry.terminated else { return nil }
            let (status, pid) = body()
            if status == 0, pid > 0 {
                entry.pid = pid
                entries[id] = entry
            }
            return (status, pid)
        }

        /// Checks whether the group leader has exited without reaping it yet (`WNOWAIT`).
        func hasExitedUnreaped(for id: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard let pid = entries[id]?.pid, pid > 0 else { return true }
            var info = siginfo_t()
            let rc = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            if rc == 0 { return info.si_pid == pid }
            return errno == ECHILD
        }

        /// Atomically claims the unreaped leader if it has exited, delivers SIGKILL to any lingering
        /// group helpers BEFORE releasing the lock or clearing the PID (so shutdown never misses it),
        /// and then reaps the leader.
        func reapIfExited(for id: UUID) -> Int32? {
            lock.lock()
            guard var entry = entries[id], let pid = entry.pid, pid > 0 else {
                lock.unlock()
                return nil
            }
            var info = siginfo_t()
            let rc = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
            guard (rc == 0 && info.si_pid == pid) || (rc < 0 && errno == ECHILD) else {
                lock.unlock()
                return nil
            }
            // Deliver SIGKILL under lock while leader zombie still pins the PGID and before clearing entry.pid.
            _ = kill(-pid, SIGKILL)
            entry.pid = nil
            entries[id] = entry
            lock.unlock()

            var waitStatus: Int32 = 0
            while waitpid(pid, &waitStatus, 0) < 0 && errno == EINTR {}
            return waitStatus
        }

        /// Sends SIGTERM to the isolated process group while keeping the leader registered and unreaped.
        func signalTerm(for id: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard let pid = entries[id]?.pid, pid > 0 else { return false }
            _ = kill(-pid, SIGTERM)
            return true
        }

        /// Atomically delivers SIGKILL under lock before clearing ownership, then reaps the leader.
        func forceKillAndReap(for id: UUID) {
            lock.lock()
            guard var entry = entries[id], let pid = entry.pid, pid > 0 else {
                lock.unlock()
                return
            }
            _ = kill(-pid, SIGKILL)
            entry.pid = nil
            entries[id] = entry
            lock.unlock()

            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }

        func isTerminated(_ id: UUID) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return closed || (entries[id]?.terminated ?? true)
        }

        func unregister(_ id: UUID) {
            lock.lock()
            entries.removeValue(forKey: id)
            lock.unlock()
        }

        /// Terminates active process groups and removes scratch directories.
        /// When `preventFutureLaunches` is true, future fetches on this gate are rejected until `reopen()`.
        public func terminateAll(preventFutureLaunches: Bool = false) {
            lock.lock()
            if preventFutureLaunches { closed = true }
            var claimed: [(pid_t?, URL)] = []
            for (id, var entry) in entries {
                entry.terminated = true
                let pid = entry.pid
                entry.pid = nil
                entries[id] = entry
                claimed.append((pid, entry.workDir))
            }
            entries.removeAll()
            lock.unlock()

            for (pid, workDir) in claimed {
                if let pid, pid > 0 {
                    // Single owner of this unreaped leader: signal the group first, then reap.
                    _ = kill(-pid, SIGKILL)
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                }
                try? FileManager.default.removeItem(at: workDir)
            }
        }
    }

    /// Synchronously kills any in-flight `agy` process groups and removes their scratch directories on the shared gate.
    public static func terminateActive() {
        RunGate.shared.terminateAll(preventFutureLaunches: false)
    }

    /// Resolves candidate `agy` executables in priority order:
    /// - Non-empty `override`: strict single explicit path.
    /// - Empty `override` (`""`): explicit Auto-detect (standard directories + `PATH`, no legacy LaunchAgent fallback).
    /// - `nil` `override` (unset preference): standard directories + `PATH`, plus optional 0.3.0 LaunchAgent fallback.
    public static func locateCandidates(override: String? = "",
                                        searchDirectories: [String]? = nil,
                                        legacyPlistURL: URL? = defaultLegacyCollectorPlist,
                                        preferredLegacyPath: String? = nil) -> [String] {
        if let override, !override.isEmpty {
            let expanded = NSString(string: override).expandingTildeInPath
            let path = URL(fileURLWithPath: expanded).standardizedFileURL.path
            return FileManager.default.isExecutableFile(atPath: path) ? [path] : []
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directories = searchDirectories ?? (
            [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        )
        var seen = Set<String>()
        var results: [String] = []
        func appendCandidate(_ rawPath: String) {
            let candidate = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard FileManager.default.isExecutableFile(atPath: candidate) else { return }
            let canonical = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
            if seen.insert(canonical).inserted {
                results.append(candidate)
            }
        }
        // Prefer any migrated or legacy 0.3.0 LaunchAgent path first when unset so upgrades keep the
        // user's working signed-in install; if outdated/broken, version probing falls back to standard dirs.
        if override == nil {
            if let preferredLegacyPath, !preferredLegacyPath.isEmpty {
                let expanded = NSString(string: preferredLegacyPath).expandingTildeInPath
                appendCandidate(expanded)
            }
            if let legacyPlistURL,
               let legacy = legacyCollectorExecutable(plistURL: legacyPlistURL) {
                appendCandidate(legacy)
            }
        }
        for dir in directories where !dir.isEmpty {
            appendCandidate(URL(fileURLWithPath: dir).appendingPathComponent("agy").path)
        }
        return results
    }

    public static let defaultLegacyCollectorPlist = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/local.quotabar.antigravity.plist")

    /// Reads the `--agy <path>` argument recorded by the legacy 0.3.0 LaunchAgent collector, if still executable.
    public static func legacyCollectorExecutable(plistURL: URL = defaultLegacyCollectorPlist) -> String? {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String],
              let flagIndex = args.firstIndex(of: "--agy"),
              flagIndex + 1 < args.count else {
            return nil
        }
        let expanded = NSString(string: args[flagIndex + 1]).expandingTildeInPath
        let path = URL(fileURLWithPath: expanded).standardizedFileURL.path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    public static func locate(override: String = "") -> String? {
        locateCandidates(override: override).first
    }

    public static func parseVersion(_ text: String) -> (Int, Int, Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"\b(\d+)\.(\d+)\.(\d+)\b"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r1 = Range(match.range(at: 1), in: text),
              let r2 = Range(match.range(at: 2), in: text),
              let r3 = Range(match.range(at: 3), in: text),
              let major = Int(text[r1]),
              let minor = Int(text[r2]),
              let patch = Int(text[r3]) else {
            return nil
        }
        return (major, minor, patch)
    }

    public static func isSupportedVersion(_ version: (Int, Int, Int)) -> Bool {
        version >= minimumVersion
    }

    /// Tries candidate executables in order under one shared timeout budget, skipping broken or
    /// outdated (< 1.5.22) binaries during `--version` while surfacing errors from a supported `agy`.
    public static func fetch(candidates: [String], timeout: TimeInterval = 45,
                             gate: RunGate = .shared) throws -> (reading: AntigravityReading, executable: String) {
        guard !candidates.isEmpty else { throw AntigravityError.missingAgy }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var lastProbeError: Error = AntigravityError.missingAgy
        for (index, candidate) in candidates.enumerated() {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw AntigravityError.timeout }
            do {
                let reading = try fetchSingle(executable: candidate, timeout: remaining, gate: gate,
                                              allowProbeFallback: index + 1 < candidates.count)
                return (reading, candidate)
            } catch let fallback as ProbeFallbackError {
                lastProbeError = fallback.underlying
                continue
            } catch {
                throw error
            }
        }
        throw lastProbeError
    }

    public static func fetch(executable: String, timeout: TimeInterval = 45,
                             gate: RunGate = .shared) throws -> AntigravityReading {
        try fetchSingle(executable: executable, timeout: timeout, gate: gate, allowProbeFallback: false)
    }

    private struct ProbeFallbackError: Error {
        let underlying: Error
    }

    private static func fetchSingle(executable: String, timeout: TimeInterval,
                                    gate: RunGate, allowProbeFallback: Bool) throws -> AntigravityReading {
        let resolvedExecutable = URL(fileURLWithPath: NSString(string: executable).expandingTildeInPath)
            .standardizedFileURL.path
        let start = ProcessInfo.processInfo.systemUptime
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-agy-\(UUID().uuidString)", isDirectory: true)
        guard let registrationID = gate.register(workDir: workDir) else {
            throw AntigravityError.unavailable
        }
        defer {
            gate.unregister(registrationID)
            try? FileManager.default.removeItem(at: workDir)
        }
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        guard !gate.isTerminated(registrationID) else { throw AntigravityError.unavailable }
        // An expired login must fail unattended rather than pop open a browser sign-in window.
        try? FileManager.default.createSymbolicLink(
            at: workDir.appendingPathComponent("open"),
            withDestinationURL: URL(fileURLWithPath: "/usr/bin/false")
        )
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = "\(workDir.path):\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"
            + (environment["PATH"] ?? "")
        environment["BROWSER"] = "/usr/bin/false"
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"

        let versionTimeout = min(5, max(0.1, timeout))
        do {
            let versionOutput = try runCommand(
                executable: resolvedExecutable,
                arguments: ["--version"],
                environment: environment,
                workingDirectory: workDir,
                gate: gate,
                registrationID: registrationID,
                timeout: versionTimeout,
                maxStdoutBytes: 64 * 1024,
                maxStderrBytes: 64 * 1024
            )
            guard versionOutput.status == 0 else {
                let combined = String(decoding: versionOutput.stderr, as: UTF8.self) + "\n"
                    + String(decoding: versionOutput.stdout, as: UTF8.self)
                throw AntigravityError.classify(combined)
            }
            let versionText = String(decoding: versionOutput.stdout, as: UTF8.self)
            guard let version = parseVersion(versionText), isSupportedVersion(version) else {
                throw AntigravityError.unsupportedVersion
            }
        } catch {
            if allowProbeFallback && !gate.isTerminated(registrationID) {
                throw ProbeFallbackError(underlying: error)
            }
            throw error
        }

        let remaining = timeout - (ProcessInfo.processInfo.systemUptime - start)
        guard remaining > 0 else { throw AntigravityError.timeout }
        // Timestamp when `usage --json` starts so an intervening newer statusLine update is never
        // overwritten by an older CLI response that finished exiting later.
        let usageStartedAt = Date()
        let usageOutput = try runCommand(
            executable: resolvedExecutable,
            arguments: ["usage", "--json"],
            environment: environment,
            workingDirectory: workDir,
            gate: gate,
            registrationID: registrationID,
            timeout: remaining,
            maxStdoutBytes: 4 * 1024 * 1024,
            maxStderrBytes: 64 * 1024
        )
        guard usageOutput.status == 0 else {
            let combined = String(decoding: usageOutput.stderr, as: UTF8.self) + "\n"
                + String(decoding: usageOutput.stdout, as: UTF8.self)
            throw AntigravityError.classify(combined)
        }
        return try AntigravityReading.parse(usageOutput.stdout, capturedAt: usageStartedAt)
    }

    private struct CommandOutput {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func addWorkingDirectory(_ path: String, to fileActions: inout posix_spawn_file_actions_t?) -> Int32 {
        if #available(macOS 26.0, *) {
            return posix_spawn_file_actions_addchdir(&fileActions, path)
        }
        return posix_spawn_file_actions_addchdir_np(&fileActions, path)
    }

    private static func runCommand(executable: String, arguments: [String],
                                   environment: [String: String], workingDirectory: URL,
                                   gate: RunGate, registrationID: UUID,
                                   timeout: TimeInterval, maxStdoutBytes: Int,
                                   maxStderrBytes: Int) throws -> CommandOutput {
        guard !gate.isTerminated(registrationID) else {
            throw AntigravityError.unavailable
        }
        var stdoutFDs: [Int32] = [-1, -1]
        var stderrFDs: [Int32] = [-1, -1]
        guard Darwin.pipe(&stdoutFDs) == 0 else { throw AntigravityError.unavailable }
        guard Darwin.pipe(&stderrFDs) == 0 else {
            Darwin.close(stdoutFDs[0]); Darwin.close(stdoutFDs[1])
            throw AntigravityError.unavailable
        }
        defer {
            if stdoutFDs[0] >= 0 { Darwin.close(stdoutFDs[0]) }
            if stdoutFDs[1] >= 0 { Darwin.close(stdoutFDs[1]) }
            if stderrFDs[0] >= 0 { Darwin.close(stderrFDs[0]) }
            if stderrFDs[1] >= 0 { Darwin.close(stderrFDs[1]) }
        }

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else { throw AntigravityError.unavailable }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        guard posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&fileActions, stdoutFDs[1], STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&fileActions, stderrFDs[1], STDERR_FILENO) == 0,
              addWorkingDirectory(workingDirectory.path, to: &fileActions) == 0 else {
            throw AntigravityError.unavailable
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else { throw AntigravityError.unavailable }
        defer { posix_spawnattr_destroy(&attr) }
        // Run in an isolated process group, close unrelated inherited FDs, clear any blocked signal
        // mask inherited from libdispatch/Swift concurrency worker threads, and restore default
        // termination signals (since parent GUI/CLI ignores SIGINT/SIGTERM/SIGPIPE) so timeout
        // cleanup delivers graceful SIGTERM to agy and any wrapper scripts before SIGKILL.
        var sigdef = sigset_t()
        sigemptyset(&sigdef)
        sigaddset(&sigdef, SIGINT)
        sigaddset(&sigdef, SIGTERM)
        sigaddset(&sigdef, SIGPIPE)
        var sigmask = sigset_t()
        sigemptyset(&sigmask)
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        guard posix_spawnattr_setflags(&attr, flags) == 0,
              posix_spawnattr_setsigdefault(&attr, &sigdef) == 0,
              posix_spawnattr_setsigmask(&attr, &sigmask) == 0,
              posix_spawnattr_setpgroup(&attr, 0) == 0 else {
            throw AntigravityError.unavailable
        }

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }

        // Atomically spawn and register the PID under the gate lock so shutdown can never miss or race a new child.
        let spawned = gate.spawn(for: registrationID) {
            var childPID: pid_t = 0
            let status = posix_spawn(&childPID, executable, &fileActions, &attr, &argv, &envp)
            return (status, childPID)
        }
        // Close parent write ends immediately so EOF arrives once the child process group closes stdout/stderr.
        Darwin.close(stdoutFDs[1]); stdoutFDs[1] = -1
        Darwin.close(stderrFDs[1]); stderrFDs[1] = -1
        guard let (spawnResult, pid) = spawned, spawnResult == 0, pid > 0 else {
            throw AntigravityError.unavailable
        }

        defer {
            // Only signal if we still own the unreaped leader; never signal after reaping.
            if gate.signalTerm(for: registrationID) {
                let graceEnd = ProcessInfo.processInfo.systemUptime + 1
                while !gate.isTerminated(registrationID)
                    && !gate.hasExitedUnreaped(for: registrationID)
                    && ProcessInfo.processInfo.systemUptime < graceEnd {
                    usleep(10_000)
                }
                gate.forceKillAndReap(for: registrationID)
            }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let stdoutFD = stdoutFDs[0]
        let stderrFD = stderrFDs[0]
        var stdoutOpen = true
        var stderrOpen = true
        var stdoutData = Data()
        var stderrData = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)

        var waitStatus: Int32?

        while (stdoutOpen || stderrOpen) && ProcessInfo.processInfo.systemUptime < deadline {
            if gate.isTerminated(registrationID) {
                throw AntigravityError.unavailable
            }
            var descriptors: [pollfd] = []
            if stdoutOpen { descriptors.append(pollfd(fd: stdoutFD, events: Int16(POLLIN), revents: 0)) }
            if stderrOpen { descriptors.append(pollfd(fd: stderrFD, events: Int16(POLLIN), revents: 0)) }
            let remainingMs = max(1, min(100, Int32((deadline - ProcessInfo.processInfo.systemUptime) * 1000)))
            let ready = descriptors.withUnsafeMutableBufferPointer { pointer in
                poll(pointer.baseAddress, nfds_t(pointer.count), remainingMs)
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw AntigravityError.unavailable
            }
            if ready > 0 {
                for descriptor in descriptors {
                    guard descriptor.revents != 0 else { continue }
                    let count = Darwin.read(descriptor.fd, &buffer, buffer.count)
                    if count > 0 {
                        if descriptor.fd == stdoutFD {
                            guard stdoutData.count + count <= maxStdoutBytes else {
                                throw AntigravityError.invalidResponse
                            }
                            stdoutData.append(contentsOf: buffer.prefix(count))
                        } else {
                            // Always drain stderr so the child cannot block, while capping retained bytes.
                            let room = maxStderrBytes - stderrData.count
                            if room > 0 {
                                stderrData.append(contentsOf: buffer.prefix(min(count, room)))
                            }
                        }
                    } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                        if descriptor.fd == stdoutFD { stdoutOpen = false } else { stderrOpen = false }
                    }
                }
            }
            if waitStatus == nil, let status = gate.reapIfExited(for: registrationID) {
                // Leader already exited while a helper inherited a pipe; reapIfExited killed the group,
                // so any remaining buffered bytes will drain to EOF on the next poll iterations.
                waitStatus = status
            }
        }

        if stdoutOpen || stderrOpen {
            throw AntigravityError.timeout
        }
        while waitStatus == nil && ProcessInfo.processInfo.systemUptime < deadline {
            if gate.isTerminated(registrationID) {
                throw AntigravityError.unavailable
            }
            if let status = gate.reapIfExited(for: registrationID) {
                waitStatus = status
                break
            }
            usleep(10_000)
        }
        guard let waitStatus else {
            throw AntigravityError.timeout
        }
        let exitCode: Int32 = (waitStatus & 0x7f) == 0 ? ((waitStatus >> 8) & 0xff) : (128 + (waitStatus & 0x7f))
        return CommandOutput(status: exitCode, stdout: stdoutData, stderr: stderrData)
    }
}
