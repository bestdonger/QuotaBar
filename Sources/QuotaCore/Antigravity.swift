import CryptoKit
import Foundation
import Darwin

public enum AntigravityError: LocalizedError, Equatable, Sendable {
    case missingAgy
    case unsupportedVersion
    case timeout
    case invalidResponse
    case noWindows
    case authentication
    case rateLimited
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .missingAgy:
            return "Antigravity CLI was not found. Install agy 1.5.22+ or choose its executable in Settings."
        case .unsupportedVersion:
            return "Antigravity CLI 1.5.22 or later is required. Update agy and try again."
        case .timeout:
            return "Antigravity did not respond within 45 seconds. Check your connection and try again."
        case .invalidResponse:
            return "Antigravity returned an unsupported response. Update agy and try again."
        case .noWindows:
            return "No Antigravity quota windows were returned for this account."
        case .authentication:
            return "Antigravity sign-in is required. Launch agy in Terminal to sign in, then refresh."
        case .rateLimited:
            return "Antigravity is rate limiting requests. Wait a moment and click Refresh Now (CLI) again."
        case .unavailable:
            return "Could not fetch Antigravity quota. Check your connection and agy sign-in, then refresh."
        }
    }

    /// Classify raw CLI or payload errors internally without propagating private text into UI or logs.
    static func classify(_ raw: String) -> AntigravityError {
        let text = raw.lowercased()
        if text.contains("sign in") || text.contains("login") || text.contains("401")
            || text.contains("unauthorized") || text.contains("unauthenticated")
            || text.contains("authentication") || text.contains("expired") {
            return .authentication
        }
        if text.contains("429") || text.contains("too many") || text.contains("rate limit")
            || text.contains("resource_exhausted") {
            return .rateLimited
        }
        if text.contains("unknown command") || text.contains("unknown flag")
            || text.contains("unrecognized command") || text.contains("flag provided but not defined") {
            return .unsupportedVersion
        }
        return .unavailable
    }
}

public struct AntigravityReading: Codable, Equatable, Sendable {
    public let capturedAt: Date
    public let groups: [Group]

    public init(capturedAt: Date, groups: [Group]) {
        self.capturedAt = capturedAt
        self.groups = groups
    }

    public struct Group: Codable, Equatable, Sendable {
        public let name: String
        public let buckets: [Bucket]

        public init(name: String, buckets: [Bucket]) {
            self.name = name
            self.buckets = buckets
        }

        public func window(for bucket: Bucket) -> QuotaWindow? {
            guard !bucket.disabled, let fraction = bucket.remainingFraction else { return nil }
            let label: String
            let minutes: Int?
            switch bucket.window {
            case "weekly": (label, minutes) = ("Weekly", 10080)
            case "5h": (label, minutes) = ("5h", 300)
            default: (label, minutes) = (bucket.name, nil)
            }
            let group = name == "Gemini Models" ? "Gemini" : name
            return QuotaWindow(id: "antigravity:" + bucket.id, label: "\(group) \(label)",
                               remaining: fraction * 100, resetAt: bucket.resetAt, minutes: minutes)
        }
    }

    public struct Bucket: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let window: String
        public let remainingFraction: Double?
        public let remainingAmount: Double?
        public let disabled: Bool
        public let resetAt: Date?

        public init(id: String, name: String, window: String, remainingFraction: Double?,
                    remainingAmount: Double? = nil, disabled: Bool = false, resetAt: Date? = nil) {
            self.id = id
            self.name = name
            self.window = window
            self.remainingFraction = remainingFraction
            self.remainingAmount = remainingAmount
            self.disabled = disabled
            self.resetAt = resetAt
        }

        enum CodingKeys: String, CodingKey {
            case id, name, window, remainingFraction, remainingAmount, disabled, resetAt
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            window = (try? container.decode(String.self, forKey: .window)) ?? ""
            remainingFraction = try container.decodeIfPresent(Double.self, forKey: .remainingFraction)
            remainingAmount = try container.decodeIfPresent(Double.self, forKey: .remainingAmount)
            disabled = (try container.decodeIfPresent(Bool.self, forKey: .disabled)) ?? false
            resetAt = try container.decodeIfPresent(Date.self, forKey: .resetAt)
        }
    }

    public var windows: [QuotaWindow] {
        var seen = Set<String>()
        return groups.flatMap { group in group.buckets.compactMap(group.window(for:)) }
            .enumerated()
            .map { index, w in
                guard seen.insert(w.id).inserted else {
                    return QuotaWindow(id: "\(w.id):\(index)", label: w.label,
                                       remaining: w.remaining, resetAt: w.resetAt, minutes: w.minutes)
                }
                return w
            }
    }

    public static func parse(_ data: Data, capturedAt: Date = Date()) throws -> AntigravityReading {
        let report: UsageReport
        do {
            report = try JSONDecoder().decode(UsageReport.self, from: data)
        } catch {
            throw AntigravityError.invalidResponse
        }
        guard report.status == "SUCCESS" else {
            if let message = report.error?.message, !message.isEmpty {
                throw AntigravityError.classify(message)
            }
            throw AntigravityError.unavailable
        }
        guard report.command?.name == "usage", let rawGroups = report.command?.data?.groups else {
            throw AntigravityError.invalidResponse
        }
        var groups: [Group] = []
        for rawGroup in rawGroups {
            var buckets: [Bucket] = []
            for rawBucket in rawGroup.buckets {
                if let fraction = rawBucket.remainingFraction {
                    guard fraction.isFinite, (0...1).contains(fraction) else {
                        throw AntigravityError.invalidResponse
                    }
                }
                let disabled = (rawBucket.disabled == true) || (rawBucket.enabled == false)
                let resetAt = rawBucket.resetTime.flatMap { Self.parseResetDate($0, relativeTo: capturedAt) }
                buckets.append(Bucket(
                    id: rawBucket.id,
                    name: rawBucket.name,
                    window: rawBucket.window ?? "",
                    remainingFraction: rawBucket.remainingFraction,
                    remainingAmount: rawBucket.remainingAmount,
                    disabled: disabled,
                    resetAt: resetAt
                ))
            }
            if !buckets.isEmpty {
                groups.append(Group(name: rawGroup.name, buckets: buckets))
            }
        }
        guard !groups.isEmpty else { throw AntigravityError.noWindows }
        return AntigravityReading(capturedAt: capturedAt, groups: groups)
    }

    /// Parses the interactive `agy` statusLine stdin JSON payload, stripping all session, workspace,
    /// transcript, and email metadata so only quota buckets remain.
    /// Returns `nil` when the payload has no quota map yet (e.g. while `agy` is initializing).
    public static func parseStatusLine(_ data: Data, capturedAt: Date = Date()) throws -> AntigravityReading? {
        try parseStatusLineWithSession(data, capturedAt: capturedAt, fallbackSessionID: nil).reading
    }

    static func parseStatusLineWithSession(_ data: Data, capturedAt: Date = Date(),
                                           fallbackSessionID: String? = nil) throws -> (reading: AntigravityReading?, sessionKey: String, launchKey: String?, rawQuotaDigest: String, relativeBucketDigests: [String: String]) {
        let payload: StatusLinePayload
        do {
            payload = try JSONDecoder().decode(StatusLinePayload.self, from: data)
        } catch {
            throw AntigravityError.invalidResponse
        }
        let sessionKey = Self.hashedSessionKey(sessionId: payload.sessionId,
                                               conversationId: payload.conversationId,
                                               fallbackSessionID: fallbackSessionID)
        let launchKey = fallbackSessionID.flatMap { id -> String? in
            let candidate = Self.hashedSessionKey(sessionId: nil, conversationId: nil, fallbackSessionID: id)
            return candidate == sessionKey ? nil : candidate
        }
        guard let quota = payload.quota, !quota.isEmpty else { return (nil, sessionKey, launchKey, "", [:]) }

        var grouped: [String: [Bucket]] = [:]
        var canonicalParts: [String] = []
        var relativeBucketDigests: [String: String] = [:]
        for (rawID, rawBucket) in quota.sorted(by: { $0.key < $1.key }) {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                continue
            }
            let fraction: Double?
            if let value = rawBucket.remainingFraction {
                guard value.isFinite, (0...1).contains(value) else { continue }
                fraction = value
            } else {
                fraction = nil
            }
            let disabled = (rawBucket.disabled == true) || (rawBucket.enabled == false)
            let amount = rawBucket.remainingAmount.flatMap { $0.isFinite ? $0 : nil }
            guard disabled || fraction != nil || amount != nil else { continue }

            let parsedResetTime = rawBucket.resetTime.flatMap { Self.parseResetDate($0, relativeTo: capturedAt) }
            let validRelativeSeconds = rawBucket.resetInSeconds.flatMap {
                ($0.isFinite && $0 >= 0 && $0 <= QuotaDisplay.maxCountdownSeconds) ? $0 : nil
            }
            let resetAt = parsedResetTime ?? validRelativeSeconds.map { capturedAt.addingTimeInterval($0) }
            let rawResetDescriptor: String
            if let parsedResetTime {
                rawResetDescriptor = "abs:\(parsedResetTime.timeIntervalSince1970.bitPattern)"
            } else if let validRelativeSeconds {
                rawResetDescriptor = "rel:\(validRelativeSeconds.bitPattern)"
            } else {
                rawResetDescriptor = "none"
            }
            let fractionBits = fraction.map { String($0.bitPattern) } ?? "nil"
            let amountBits = amount.map { String($0.bitPattern) } ?? "nil"
            let bucketCanonical = "\(id)|\(fractionBits)|\(amountBits)|\(disabled)|\(rawResetDescriptor)"
            canonicalParts.append(bucketCanonical)
            if parsedResetTime == nil, validRelativeSeconds != nil {
                relativeBucketDigests[id] = bucketCanonical
            }

            let meta = Self.statusLineBucketMetadata(for: id)
            let bucket = Bucket(
                id: id,
                name: meta.name,
                window: meta.window,
                remainingFraction: fraction,
                remainingAmount: amount,
                disabled: disabled,
                resetAt: resetAt
            )
            grouped[meta.group, default: []].append(bucket)
        }
        guard !grouped.isEmpty else { return (nil, sessionKey, launchKey, "", [:]) }

        let groupOrder: (String) -> (Int, String) = { name in
            switch name {
            case "Gemini Models": return (0, name)
            case "Claude and GPT models": return (1, name)
            default: return (2, name)
            }
        }
        let bucketOrder: (Bucket) -> (Int, String) = { bucket in
            switch bucket.window {
            case "weekly": return (0, bucket.id)
            case "5h": return (1, bucket.id)
            default: return (2, bucket.id)
            }
        }
        let groups = grouped
            .sorted { groupOrder($0.key) < groupOrder($1.key) }
            .map { name, buckets in
                Group(name: name, buckets: buckets.sorted { bucketOrder($0) < bucketOrder($1) })
            }
        let digest = SHA256.hash(data: Data(canonicalParts.joined(separator: "\n").utf8))
        let rawQuotaDigest = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return (AntigravityReading(capturedAt: capturedAt, groups: groups), sessionKey, launchKey, rawQuotaDigest, relativeBucketDigests)
    }

    private static func hashedSessionKey(sessionId: String?, conversationId: String?,
                                         fallbackSessionID: String?) -> String {
        let conversation = [sessionId, conversationId]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let launch = fallbackSessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLaunch = (launch?.isEmpty == false) ? launch : nil
        let identifier: String?
        switch (effectiveLaunch, conversation) {
        case let (l?, c?): identifier = "\(l)|\(c)"
        case let (l?, nil): identifier = l
        case let (nil, c?): identifier = c
        case (nil, nil): identifier = nil
        }
        guard let identifier else { return "default" }
        let digest = SHA256.hash(data: Data(identifier.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func statusLineBucketMetadata(for id: String) -> (group: String, name: String, window: String) {
        switch id {
        case "gemini-weekly": return ("Gemini Models", "Weekly Limit Remaining", "weekly")
        case "gemini-5h": return ("Gemini Models", "Five Hour Limit Remaining", "5h")
        case "3p-weekly": return ("Claude and GPT models", "Weekly Limit Remaining", "weekly")
        case "3p-5h": return ("Claude and GPT models", "Five Hour Limit Remaining", "5h")
        default:
            if id.hasSuffix("-weekly") {
                let prefix = String(id.dropLast("-weekly".count))
                return (prefix.isEmpty ? id : prefix, "Weekly Limit Remaining", "weekly")
            }
            if id.hasSuffix("-5h") {
                let prefix = String(id.dropLast("-5h".count))
                return (prefix.isEmpty ? id : prefix, "Five Hour Limit Remaining", "5h")
            }
            return (id, id, "")
        }
    }

    private static func parseResetDate(_ raw: String, relativeTo capturedAt: Date) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = basic.date(from: trimmed) ?? fractional.date(from: trimmed) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let year = calendar.component(.year, from: date)
        guard (1971...2200).contains(year),
              date.timeIntervalSince1970.isFinite,
              date.timeIntervalSince(capturedAt) <= QuotaDisplay.maxCountdownSeconds else {
            return nil
        }
        return date
    }
}

/// Local privacy-stripped cache for Antigravity quota populated by interactive `agy` `statusLine`
/// callbacks or an explicit manual refresh.
public enum AntigravityCache {
    public static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/QuotaBar", isDirectory: true)
    public static let filename = "antigravity-quota.json"
    private static let lockFilename = ".antigravity-quota.lock"
    private static let sessionStateFilename = ".antigravity-statusline-state.json"
    public static let maxTrackedSessions = 1024
    private static let sessionRetentionSeconds: TimeInterval = 30 * 86_400
    public static let defaultThrottleSeconds: TimeInterval = 30
    public static let maxFutureSkewSeconds: TimeInterval = 30
    public static let defaultLockTimeoutSeconds: TimeInterval = 3.0

    public static func fileURL(in directory: URL = defaultDirectory) -> URL {
        directory.appendingPathComponent(filename)
    }

    /// Returns `true` when `existing` is legitimately newer than `candidate` within normal clock skew.
    /// If `existing.capturedAt` lies further in the future than `maxFutureSkewSeconds` relative to
    /// `now` (e.g. after a backward system clock adjustment), returns `false` so fresh readings recover.
    public static func isNewer(_ existing: AntigravityReading, than candidate: AntigravityReading,
                               now: Date = Date()) -> Bool {
        let referenceNow = max(now, candidate.capturedAt)
        guard existing.capturedAt <= referenceNow.addingTimeInterval(maxFutureSkewSeconds) else {
            return false
        }
        return existing.capturedAt > candidate.capturedAt
    }

    public static func read(from directory: URL = defaultDirectory) throws -> AntigravityReading {
        let data = try Data(contentsOf: fileURL(in: directory))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let reading = try decoder.decode(AntigravityReading.self, from: data)
        guard reading.capturedAt.timeIntervalSince1970.isFinite,
              !reading.groups.isEmpty,
              reading.groups.allSatisfy({ !$0.buckets.isEmpty }),
              reading.groups.flatMap(\.buckets).compactMap(\.remainingFraction).allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Sanitize out-of-range reset dates so a malformed cache can never trap countdown rendering.
        let sanitizedGroups = reading.groups.map { group in
            AntigravityReading.Group(
                name: group.name,
                buckets: group.buckets.map { bucket in
                    let safeReset = bucket.resetAt.flatMap { reset -> Date? in
                        guard reset.timeIntervalSince1970.isFinite,
                              reset.timeIntervalSince(reading.capturedAt) <= QuotaDisplay.maxCountdownSeconds else {
                            return nil
                        }
                        return reset
                    }
                    return AntigravityReading.Bucket(
                        id: bucket.id, name: bucket.name, window: bucket.window,
                        remainingFraction: bucket.remainingFraction,
                        remainingAmount: bucket.remainingAmount,
                        disabled: bucket.disabled,
                        resetAt: safeReset
                    )
                }
            )
        }
        return AntigravityReading(capturedAt: reading.capturedAt, groups: sanitizedGroups)
    }

    /// Writes the snapshot atomically with owner-only (`0600`) permissions unless the cache already
    /// holds a strictly newer (non-future) capture or `commit` declines the atomic replacement.
    /// `shouldContinue` is polled while waiting for the cache lock; `commit` wraps the final atomic
    /// `rename` so callers can serialize invalidation with cache replacement.
    /// Returns `true` when the cache file was written.
    @discardableResult
    public static func write(_ reading: AntigravityReading, to directory: URL = defaultDirectory,
                             now: Date = Date(),
                             lockTimeout: TimeInterval = defaultLockTimeoutSeconds,
                             shouldContinue: () -> Bool = { true },
                             commit: ((() throws -> Void) throws -> Bool)? = nil) throws -> Bool {
        guard shouldContinue() else { return false }
        return try withLock(in: directory, timeout: lockTimeout, shouldContinue: shouldContinue) {
            guard shouldContinue() else { return false }
            if let existing = try? read(from: directory),
               isNewer(existing, than: reading, now: now) {
                return false
            }
            return try writeUnlocked(reading, to: directory, commit: commit)
        }
    }

    /// Identifies the enclosing `agy` launch (PID + kernel start time) when statusLine JSON omits
    /// `session_id` and `conversation_id` (or when launch-scoping conversations), resolving through
    /// macOS `/bin/sh` wrappers (whose `p_comm` is `bash` or `dash`).
    public static func callerLaunchIdentifier() -> String? {
        func procInfo(_ pid: pid_t) -> (ppid: pid_t, startSec: Int, startUsec: Int32, comm: String)? {
            guard pid > 1 else { return nil }
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.size
            guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0 else {
                return nil
            }
            let ppid = info.kp_eproc.e_ppid
            let start = info.kp_proc.p_starttime
            let comm = withUnsafePointer(to: info.kp_proc.p_comm) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) {
                    String(cString: $0)
                }
            }
            return (ppid, start.tv_sec, start.tv_usec, comm)
        }
        // First collect nearby ancestors so we always bind directly to an enclosing `agy` process
        // regardless of what shell wrapper (sh/bash/dash/zsh) invoked statusLine.
        var ancestors: [(pid: pid_t, info: (ppid: pid_t, startSec: Int, startUsec: Int32, comm: String))] = []
        var cursor = getppid()
        for _ in 0..<6 {
            guard let info = procInfo(cursor) else { break }
            ancestors.append((cursor, info))
            if info.ppid <= 1 || info.ppid == cursor { break }
            cursor = info.ppid
        }
        guard !ancestors.isEmpty else { return nil }
        if let agy = ancestors.first(where: { $0.info.comm == "agy" }) {
            return "proc:\(agy.pid):\(agy.info.startSec).\(agy.info.startUsec)"
        }
        let transientShells: Set<String> = ["sh", "bash", "dash"]
        var chosen = ancestors[0]
        for ancestor in ancestors.dropFirst() {
            guard transientShells.contains(chosen.info.comm) else { break }
            chosen = ancestor
        }
        return "proc:\(chosen.pid):\(chosen.info.startSec).\(chosen.info.startUsec)"
    }

    /// Parses interactive `agy` statusLine JSON and updates the cache when a session reports a new
    /// or changed quota reading (throttling identical cross-session writes within `throttleSeconds`).
    /// Repeated unchanged callbacks from the same session update callback recency separately for LRU
    /// tracking without overwriting fresher readings or advancing `capturedAt` to hide staleness.
    /// Still recovers if the cached timestamp lies far in the future after a backward clock jump.
    /// Returns `true` when the cache file was written, `false` when skipped/throttled.
    @discardableResult
    public static func ingestStatusLine(_ data: Data, to directory: URL = defaultDirectory,
                                        now: Date = Date(),
                                        throttleSeconds: TimeInterval = defaultThrottleSeconds,
                                        lockTimeout: TimeInterval = defaultLockTimeoutSeconds,
                                        fallbackSessionID: String? = nil) throws -> Bool {
        let parsed = try AntigravityReading.parseStatusLineWithSession(
            data, capturedAt: now, fallbackSessionID: fallbackSessionID
        )
        guard let reading = parsed.reading else {
            return false
        }
        return try withLock(in: directory, timeout: lockTimeout) {
            let existing = try? read(from: directory)
            var state = readStatusLineState(from: directory)
            let directRef = state.sessions[parsed.sessionKey]
            let launchRef = parsed.launchKey.flatMap { state.sessions[$0] }
            let candidateRefs = [directRef, launchRef].compactMap { $0 }
            let existingIsFuture = existing.map {
                $0.capturedAt > now.addingTimeInterval(maxFutureSkewSeconds)
            } ?? false

            // Normalize unchanged relative-reset buckets BEFORE late-rejection recording and duplicate
            // checks so a frozen relative countdown never shifts its stored deadline forward.
            let readingToStore: AntigravityReading
            if !existingIsFuture, !parsed.relativeBucketDigests.isEmpty, !candidateRefs.isEmpty {
                readingToStore = preservingUnchangedRelativeResets(
                    in: reading,
                    candidateRefs: candidateRefs,
                    snapshots: state.snapshots,
                    currentRelativeDigests: parsed.relativeBucketDigests
                )
            } else {
                readingToStore = reading
            }

            if let existing, isNewer(existing, than: readingToStore, now: now) {
                // Reject the older write without replacing the cache, but still record what this
                // session/launch reported (preserving unchanged deadlines and never regressing a newer entry)
                // so a later unchanged repeat cannot look like a fresh reading.
                var updatedState = false
                if state.sessions[parsed.sessionKey].map({ $0.seenAt <= now }) ?? true {
                    recordSession(&state, key: parsed.sessionKey, groups: readingToStore.groups,
                                  rawQuotaDigest: parsed.rawQuotaDigest,
                                  relativeBucketDigests: parsed.relativeBucketDigests, now: now)
                    updatedState = true
                }
                if let launchKey = parsed.launchKey,
                   state.sessions[launchKey].map({ $0.seenAt <= now }) ?? true {
                    recordSession(&state, key: launchKey, groups: readingToStore.groups,
                                  rawQuotaDigest: parsed.rawQuotaDigest,
                                  relativeBucketDigests: parsed.relativeBucketDigests, now: now)
                    updatedState = true
                }
                if updatedState {
                    writeStatusLineState(state, to: directory, now: now)
                }
                return false
            }

            func matchesSessionRef(_ ref: StatusLineState.SessionRef) -> Bool {
                if !parsed.rawQuotaDigest.isEmpty && ref.rawQuotaDigest == parsed.rawQuotaDigest {
                    return true
                }
                if let groups = state.snapshots[ref.snapshotID],
                   effectivelyEqual(groups, readingToStore.groups, referenceNow: now) {
                    return true
                }
                return false
            }
            let matchedRef = candidateRefs.first(where: matchesSessionRef)

            if existing != nil, !existingIsFuture, let matchedRef {
                // Track callback receipt and latest equivalent raw payload digest separately from
                // quota freshness, throttling sidecar writes to avoid waking the folder watcher on repeats.
                // Also record the deduplicated reading under the active conversation key when it came
                // from the launch record so a later conversation switch cannot treat the same sample as new.
                let needsSyncToDirect = directRef?.snapshotID != matchedRef.snapshotID
                    || directRef?.rawQuotaDigest != matchedRef.rawQuotaDigest
                let digestChanged = !parsed.rawQuotaDigest.isEmpty
                    && matchedRef.rawQuotaDigest != parsed.rawQuotaDigest
                let staleRecency = now.timeIntervalSince(matchedRef.seenAt) >= throttleSeconds
                    || now < matchedRef.seenAt
                if needsSyncToDirect || digestChanged || staleRecency {
                    let refreshed = StatusLineState.SessionRef(
                        snapshotID: matchedRef.snapshotID,
                        rawQuotaDigest: parsed.rawQuotaDigest.isEmpty ? matchedRef.rawQuotaDigest : parsed.rawQuotaDigest,
                        relativeBucketDigests: parsed.relativeBucketDigests.isEmpty ? matchedRef.relativeBucketDigests : parsed.relativeBucketDigests,
                        seenAt: now
                    )
                    state.sessions[parsed.sessionKey] = refreshed
                    if let launchKey = parsed.launchKey,
                       launchRef == nil || launchRef?.snapshotID == matchedRef.snapshotID {
                        state.sessions[launchKey] = refreshed
                    }
                    writeStatusLineState(state, to: directory, now: now)
                }
                return false
            }

            let matchesExistingCache: Bool
            if let existing {
                let rawMatchesExisting = !parsed.rawQuotaDigest.isEmpty
                    && state.lastCacheRawQuotaDigest == parsed.rawQuotaDigest
                    && state.lastCacheCapturedAt == existing.capturedAt
                matchesExistingCache = rawMatchesExisting
                    || effectivelyEqual(existing.groups, readingToStore.groups, referenceNow: now)
            } else {
                matchesExistingCache = false
            }

            if let existing, !existingIsFuture,
               matchesExistingCache,
               readingToStore.capturedAt >= existing.capturedAt,
               readingToStore.capturedAt.timeIntervalSince(existing.capturedAt) < throttleSeconds {
                // Another launch/session recently recorded the exact same balance; register this launch
                // with the cached deadlines on disk so a later partial update cannot shift unchanged resets.
                recordSession(&state, key: parsed.sessionKey, groups: existing.groups,
                              rawQuotaDigest: parsed.rawQuotaDigest,
                              relativeBucketDigests: parsed.relativeBucketDigests, now: now)
                if let launchKey = parsed.launchKey {
                    recordSession(&state, key: launchKey, groups: existing.groups,
                                  rawQuotaDigest: parsed.rawQuotaDigest,
                                  relativeBucketDigests: parsed.relativeBucketDigests, now: now)
                }
                writeStatusLineState(state, to: directory, now: now)
                return false
            }

            _ = try writeUnlocked(readingToStore, to: directory)
            state.lastCacheRawQuotaDigest = parsed.rawQuotaDigest.isEmpty ? nil : parsed.rawQuotaDigest
            state.lastCacheCapturedAt = readingToStore.capturedAt
            recordSession(&state, key: parsed.sessionKey, groups: readingToStore.groups,
                          rawQuotaDigest: parsed.rawQuotaDigest,
                          relativeBucketDigests: parsed.relativeBucketDigests, now: now)
            if let launchKey = parsed.launchKey {
                recordSession(&state, key: launchKey, groups: readingToStore.groups,
                              rawQuotaDigest: parsed.rawQuotaDigest,
                              relativeBucketDigests: parsed.relativeBucketDigests, now: now)
            }
            writeStatusLineState(state, to: directory, now: now)
            return true
        }
    }

    private struct StatusLineState: Codable {
        struct SessionRef: Codable {
            let snapshotID: String
            let rawQuotaDigest: String?
            let relativeBucketDigests: [String: String]?
            let seenAt: Date
        }
        var nextID: Int = 1
        var lastCacheRawQuotaDigest: String?
        var lastCacheCapturedAt: Date?
        var snapshots: [String: [AntigravityReading.Group]] = [:]
        var sessions: [String: SessionRef] = [:]
    }

    private static func preservingUnchangedRelativeResets(
        in reading: AntigravityReading,
        candidateRefs: [StatusLineState.SessionRef],
        snapshots: [String: [AntigravityReading.Group]],
        currentRelativeDigests: [String: String]
    ) -> AntigravityReading {
        let candidates: [(digests: [String: String], bucketsByID: [String: AntigravityReading.Bucket])] = candidateRefs.compactMap { ref in
            guard let digests = ref.relativeBucketDigests, !digests.isEmpty,
                  let groups = snapshots[ref.snapshotID] else { return nil }
            let byID = Dictionary(groups.flatMap(\.buckets).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
            return (digests, byID)
        }
        guard !candidates.isEmpty else { return reading }
        let updatedGroups = reading.groups.map { group in
            AntigravityReading.Group(
                name: group.name,
                buckets: group.buckets.map { bucket in
                    guard let currentDigest = currentRelativeDigests[bucket.id] else { return bucket }
                    for candidate in candidates {
                        if candidate.digests[bucket.id] == currentDigest,
                           let preservedReset = candidate.bucketsByID[bucket.id]?.resetAt {
                            return AntigravityReading.Bucket(
                                id: bucket.id, name: bucket.name, window: bucket.window,
                                remainingFraction: bucket.remainingFraction,
                                remainingAmount: bucket.remainingAmount,
                                disabled: bucket.disabled,
                                resetAt: preservedReset
                            )
                        }
                    }
                    return bucket
                }
            )
        }
        return AntigravityReading(capturedAt: reading.capturedAt, groups: updatedGroups)
    }

    private static func recordSession(_ state: inout StatusLineState, key: String,
                                      groups: [AntigravityReading.Group], rawQuotaDigest: String,
                                      relativeBucketDigests: [String: String], now: Date) {
        let snapshotID: String
        if let match = state.snapshots.first(where: { effectivelyEqual($0.value, groups, referenceNow: now) }) {
            snapshotID = match.key
        } else {
            snapshotID = String(state.nextID)
            state.nextID += 1
            state.snapshots[snapshotID] = groups
        }
        state.sessions[key] = StatusLineState.SessionRef(
            snapshotID: snapshotID,
            rawQuotaDigest: rawQuotaDigest,
            relativeBucketDigests: relativeBucketDigests.isEmpty ? nil : relativeBucketDigests,
            seenAt: now
        )
    }

    private static func readStatusLineState(from directory: URL) -> StatusLineState {
        let url = directory.appendingPathComponent(sessionStateFilename)
        guard let data = try? Data(contentsOf: url) else { return StatusLineState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode(StatusLineState.self, from: data)) ?? StatusLineState()
    }

    private static func writeStatusLineState(_ state: StatusLineState, to directory: URL, now: Date) {
        var pruned = state
        let cutoff = now.addingTimeInterval(-sessionRetentionSeconds)
        pruned.sessions = pruned.sessions.filter { $0.value.seenAt >= cutoff }
        if pruned.sessions.count > maxTrackedSessions {
            let newest = pruned.sessions.sorted { $0.value.seenAt > $1.value.seenAt }.prefix(maxTrackedSessions)
            pruned.sessions = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        let referenced = Set(pruned.sessions.values.map(\.snapshotID))
        pruned.snapshots = pruned.snapshots.filter { referenced.contains($0.key) }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(pruned) else { return }
        let target = directory.appendingPathComponent(sessionStateFilename)
        _ = try? writeAtomic(data, to: target, in: directory)
    }

    private static func withLock<T>(in directory: URL, timeout: TimeInterval = defaultLockTimeoutSeconds,
                                    shouldContinue: () -> Bool = { true },
                                    _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockURL = directory.appendingPathComponent(lockFilename)
        let deadline = ProcessInfo.processInfo.systemUptime + max(0, timeout)
        var lockFD: Int32 = -1
        while true {
            guard shouldContinue() else { throw CancellationError() }
            lockFD = Darwin.open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, S_IRUSR | S_IWUSR)
            if lockFD >= 0 { break }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    throw POSIXError(.EAGAIN)
                }
                usleep(10_000)
                continue
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = Darwin.close(lockFD) }
        return try body()
    }

    @discardableResult
    private static func writeUnlocked(_ reading: AntigravityReading, to directory: URL,
                                      commit: ((() throws -> Void) throws -> Bool)? = nil) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(reading)
        return try writeAtomic(data, to: fileURL(in: directory), in: directory, commit: commit)
    }

    @discardableResult
    private static func writeAtomic(_ data: Data, to target: URL, in directory: URL,
                                    commit: ((() throws -> Void) throws -> Bool)? = nil) throws -> Bool {
        let tempURL = directory.appendingPathComponent(".antigravity-quota-\(UUID().uuidString).tmp")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var moved = false
        var fdClosed = false
        defer {
            if !fdClosed { _ = Darwin.close(fd) }
            if !moved { try? FileManager.default.removeItem(at: tempURL) }
        }
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                written += count
            }
        }
        fdClosed = true
        if Darwin.close(fd) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let renameAction: () throws -> Void = {
            guard Darwin.rename(tempURL.path, target.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            moved = true
        }
        if let commit {
            return try commit(renameAction)
        }
        try renameAction()
        return true
    }

    private static func effectivelyEqual(_ lhs: [AntigravityReading.Group],
                                         _ rhs: [AntigravityReading.Group],
                                         referenceNow: Date) -> Bool {
        let left = lhs.flatMap(\.buckets)
        let right = rhs.flatMap(\.buckets)
        guard left.count == right.count else { return false }
        let leftByID = Dictionary(left.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rightByID = Dictionary(right.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard leftByID.count == left.count, rightByID.count == right.count,
              leftByID.keys == rightByID.keys else { return false }
        for (id, b1) in leftByID {
            guard let b2 = rightByID[id],
                  b1.remainingFraction == b2.remainingFraction,
                  b1.remainingAmount == b2.remainingAmount,
                  b1.disabled == b2.disabled else { return false }
            switch (b1.resetAt, b2.resetAt) {
            case (nil, nil): break
            case let (d1?, d2?):
                // Once a window's reset has elapsed (<= referenceNow), repeated reset_in_seconds == 0
                // callbacks still represent the same "Reset pending" state until a new future reset arrives.
                if d1 <= referenceNow && d2 <= referenceNow { break }
                guard abs(d1.timeIntervalSince(d2)) < 5 else { return false }
            default: return false
            }
        }
        return true
    }
}

private struct UsageReport: Decodable {
    let status: String?
    let error: FlexibleError?
    let command: UsageCommand?
}

private struct FlexibleError: Decodable {
    let message: String

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let text = try? container.decode(String.self) {
            message = text
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = (try? container.decode(String.self, forKey: .message)) ?? ""
    }

    enum CodingKeys: String, CodingKey { case message }
}

private struct UsageCommand: Decodable {
    let name: String?
    let data: UsageData?
}

private struct UsageData: Decodable {
    let groups: [RawGroup]?
}

private struct RawGroup: Decodable {
    let name: String
    let buckets: [RawBucket]
}

private struct RawBucket: Decodable {
    let id: String
    let name: String
    let window: String?
    let remainingFraction: Double?
    let remainingAmount: Double?
    let disabled: Bool?
    let enabled: Bool?
    let resetTime: String?

    enum CodingKeys: String, CodingKey {
        case id, name, window, disabled, enabled
        case remainingFraction = "remaining_fraction"
        case remainingAmount = "remaining_amount"
        case resetTime = "reset_time"
    }
}

private struct StatusLinePayload: Decodable {
    let sessionId: String?
    let conversationId: String?
    let quota: [String: RawStatusLineBucket]?

    enum CodingKeys: String, CodingKey {
        case quota
        case sessionId = "session_id"
        case conversationId = "conversation_id"
    }
}

private struct RawStatusLineBucket: Decodable {
    let remainingFraction: Double?
    let remainingAmount: Double?
    let disabled: Bool?
    let enabled: Bool?
    let resetTime: String?
    let resetInSeconds: Double?

    enum CodingKeys: String, CodingKey {
        case disabled, enabled
        case remainingFraction = "remaining_fraction"
        case remainingAmount = "remaining_amount"
        case resetTime = "reset_time"
        case resetInSeconds = "reset_in_seconds"
    }
}
