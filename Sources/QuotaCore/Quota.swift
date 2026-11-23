import Foundation

public struct RateWindow: Decodable, Sendable {
    public let usedPercent: Double
    public let windowDurationMins: Int?
    public let resetsAt: Double?
}

public struct RateSnapshot: Decodable, Sendable {
    public let limitId: String?
    public let limitName: String?
    public let primary: RateWindow?
    public let secondary: RateWindow?
}

public struct RateResponse: Decodable, Sendable {
    public let rateLimits: RateSnapshot?
    public let rateLimitsByLimitId: [String: RateSnapshot]?
    public let ordinaryUsageAllowed: Bool?
}

public struct QuotaWindow: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let remaining: Double
    public let resetAt: Date?
    public let minutes: Int?
    public var isWeekly: Bool { minutes == 10080 }

    public init(id: String, label: String, remaining: Double, resetAt: Date?, minutes: Int?) {
        self.id = id; self.label = label; self.remaining = remaining
        self.resetAt = resetAt; self.minutes = minutes
    }

    public var percent: String { "\(Int(remaining.rounded()))%" }

    public static func parse(_ data: Data) throws -> (windows: [QuotaWindow], allowed: Bool?) {
        let response = try JSONDecoder().decode(RateResponse.self, from: data)
        var snapshots: [(String, RateSnapshot)] = []
        if let mapped = response.rateLimitsByLimitId, !mapped.isEmpty {
            snapshots = mapped.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        } else if let snapshot = response.rateLimits {
            snapshots = [(snapshot.limitId ?? "codex", snapshot)]
        }
        var windows: [QuotaWindow] = []
        for (bucket, snapshot) in snapshots {
            for (slot, raw) in [("primary", snapshot.primary), ("secondary", snapshot.secondary)] {
                guard let raw else { continue }
                guard raw.usedPercent.isFinite, (0...100).contains(raw.usedPercent) else {
                    throw QuotaError.invalidResponse
                }
                let duration = raw.windowDurationMins
                let base: String
                switch duration {
                case 10080: base = "Weekly"
                case 1440: base = "Daily"
                case let m? where m > 0 && m % 60 == 0: base = "\(m / 60)h"
                case let m? where m > 0: base = "\(m)m"
                default: base = slot.capitalized
                }
                let label = bucket == "codex" ? base : "\(snapshot.limitName ?? bucket) · \(base)"
                // Duration-based identity survives primary/secondary slot changes.
                let identity = duration.map(String.init) ?? slot
                windows.append(QuotaWindow(
                    id: "\(bucket):\(identity)", label: label,
                    remaining: 100 - raw.usedPercent,
                    resetAt: raw.resetsAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil },
                    minutes: duration
                ))
            }
        }
        guard !windows.isEmpty else { throw QuotaError.noWindows }
        // Preserve unusual duplicate-duration windows without colliding SwiftUI identities.
        var seen = Set<String>()
        windows = windows.enumerated().map { index, w in
            guard seen.insert(w.id).inserted else {
                return QuotaWindow(id: "\(w.id):\(index)", label: w.label,
                    remaining: w.remaining, resetAt: w.resetAt, minutes: w.minutes)
            }
            return w
        }
        return (windows, response.ordinaryUsageAllowed)
    }
}

public enum QuotaError: LocalizedError {
    case missingCodex, timeout, serverExited, invalidResponse, noWindows, authentication, unavailable, rateLimited
    public var errorDescription: String? {
        switch self {
        case .missingCodex: return "Codex was not found. Install Codex CLI or choose its executable in Settings."
        case .timeout: return "Codex did not respond within 30 seconds. Check your connection and try again."
        case .serverExited: return "Codex stopped unexpectedly. Check that Codex CLI runs in Terminal."
        case .invalidResponse: return "Codex returned an unsupported response. Update Codex CLI and try again."
        case .noWindows: return "No subscription quota windows were returned for this account."
        case .authentication: return "Subscription sign-in is required. Run codex login in Terminal, then refresh."
        case .unavailable: return "Could not fetch quota. Check your connection and Codex sign-in, then refresh."
        case .rateLimited: return "The service is rate limiting requests. QuotaBar will retry later."
        }
    }
}

public struct DisplaySettings: Equatable, Sendable {
    public var showQuota: Bool
    public var showCountdown: Bool
    /// nil means the default: weekly windows only. Empty means no selected windows.
    public var selectedIDs: Set<String>?
    public init(showQuota: Bool = true, showCountdown: Bool = true, selectedIDs: Set<String>? = nil) {
        self.showQuota = showQuota; self.showCountdown = showCountdown; self.selectedIDs = selectedIDs
    }
    public func selects(_ window: QuotaWindow) -> Bool {
        selectedIDs?.contains(window.id) ?? window.isWeekly
    }
}

public enum QuotaDisplay {
    public static func countdown(to reset: Date?, now: Date) -> String {
        guard let reset else { return "Reset unknown" }
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return "Reset pending" }
        let total = Int(ceil(seconds / 60))
        let days = total / 1440, hours = total % 1440 / 60, minutes = total % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    public static func title(windows: [QuotaWindow], settings: DisplaySettings, now: Date,
                             stale: Bool, hasLoaded: Bool, loading: Bool, blocked: Bool = false,
                             compactSingleWindow: Bool = false) -> String {
        guard settings.showQuota || settings.showCountdown else { return "" }
        if settings.selectedIDs?.isEmpty == true { return "" }
        guard hasLoaded else { return loading ? "Loading…" : "Unavailable" }
        let suffix = (blocked ? " · Restricted" : "") + (stale ? " · Stale" : "")
        let selected = windows.filter(settings.selects)
        guard !selected.isEmpty else {
            return (settings.selectedIDs == nil ? "Weekly: Unavailable" : "Selected window unavailable") + suffix
        }
        let title = selected.map { w in
            var pieces: [String] = []
            if settings.showQuota { pieces.append(w.percent) }
            if settings.showCountdown { pieces.append(countdown(to: w.resetAt, now: now)) }
            let values = pieces.joined(separator: " · ")
            return compactSingleWindow && selected.count == 1 ? values : "\(w.label): \(values)"
        }.joined(separator: " | ")
        return title + suffix
    }

    public static func retryDelay(minutes: Int, failures: Int) -> TimeInterval {
        let base = Double([1, 5, 10, 15].contains(minutes) ? minutes : 1) * 60
        return min(3600, base * pow(2, Double(min(max(0, failures), 4))))
    }
}
