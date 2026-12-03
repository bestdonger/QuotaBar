import Foundation

public struct RateWindow: Decodable, Sendable {
    public let usedPercent: Double
    public let windowDurationMins: Int?
    public let resetsAt: Double?
}

public struct CreditsSnapshot: Decodable, Equatable, Sendable {
    public let hasCredits: Bool
    public let unlimited: Bool
    public let balance: String?

    public init(hasCredits: Bool, unlimited: Bool, balance: String? = nil) {
        self.hasCredits = hasCredits
        self.unlimited = unlimited
        self.balance = balance
    }

    private enum CodingKeys: String, CodingKey {
        case hasCredits, unlimited, balance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasCredits = try container.decode(Bool.self, forKey: .hasCredits)
        unlimited = try container.decode(Bool.self, forKey: .unlimited)
        if let text = try? container.decodeIfPresent(String.self, forKey: .balance) {
            balance = text
        } else if let number = try? container.decodeIfPresent(Double.self, forKey: .balance), number.isFinite {
            balance = String(number)
        } else {
            balance = nil
        }
    }

    public var isAvailable: Bool { unlimited || hasCredits }

    public var numericBalance: Double? {
        guard let raw = balance?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              !raw.lowercased().hasPrefix("0x"),
              let value = Double(raw), value.isFinite, value >= 0, value <= 1e15 else {
            return nil
        }
        return value
    }

    private static func formatNumber(_ value: Double, maxFractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maxFractionDigits
        return formatter.string(from: NSNumber(value: value)) ?? "\(Int(value.rounded()))"
    }

    public var panelValue: String {
        if unlimited { return "Unlimited" }
        guard hasCredits else { return "Unavailable" }
        guard let value = numericBalance else { return "Available" }
        if value == 0 { return "0 credits" }
        if value < 0.5 { return "<1 credit" }
        let rounded = value.rounded()
        let formatted = Self.formatNumber(rounded, maxFractionDigits: 0)
        return rounded == 1 ? "1 credit" : "\(formatted) credits"
    }

    public var menuValue: String {
        if unlimited { return "Unlimited" }
        guard hasCredits else { return "Unavailable" }
        guard let value = numericBalance else { return "Available" }
        if value == 0 { return "0" }
        if value < 0.5 { return "<1" }
        return Self.formatNumber(value.rounded(), maxFractionDigits: 0)
    }

    public var compactMenuValue: String {
        if unlimited { return "Unlimited" }
        guard hasCredits else { return "Unavailable" }
        guard let value = numericBalance else { return "Credits" }
        if value == 0 { return "0 cr" }
        if value < 0.5 { return "<1 cr" }
        return "\(Self.formatNumber(value.rounded(), maxFractionDigits: 0)) cr"
    }

    public var detailText: String {
        if unlimited { return "Unlimited purchased credits" }
        guard hasCredits else { return "No purchased credits" }
        guard let value = numericBalance else { return "Purchased credits available" }
        if value == 0 { return "Purchased credits balance: 0 credits" }
        if value < 0.01 { return "Purchased credits balance: <0.01 credits" }
        let isWhole = abs(value - value.rounded()) < 0.005
        let formatted = Self.formatNumber(isWhole ? value.rounded() : value, maxFractionDigits: isWhole ? 0 : 2)
        let unit = (isWhole && value.rounded() == 1) ? "credit" : "credits"
        return "Purchased credits balance: \(formatted) \(unit)"
    }
}

public struct RateSnapshot: Decodable, Sendable {
    public let limitId: String?
    public let limitName: String?
    public let primary: RateWindow?
    public let secondary: RateWindow?
    public let credits: CreditsSnapshot?

    private enum CodingKeys: String, CodingKey {
        case limitId, limitName, primary, secondary, credits
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limitId = try container.decodeIfPresent(String.self, forKey: .limitId)
        limitName = try container.decodeIfPresent(String.self, forKey: .limitName)
        primary = try container.decodeIfPresent(RateWindow.self, forKey: .primary)
        secondary = try container.decodeIfPresent(RateWindow.self, forKey: .secondary)
        // Decode credits independently so an unexpected credits payload never hides valid subscription windows.
        credits = try? container.decodeIfPresent(CreditsSnapshot.self, forKey: .credits)
    }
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

    public static func parse(_ data: Data) throws -> QuotaResult {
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
        let credits = extractCredits(from: response, sortedSnapshots: snapshots)
        guard !windows.isEmpty || credits != nil else { throw QuotaError.noWindows }
        // Preserve unusual duplicate-duration windows without colliding SwiftUI identities.
        var seen = Set<String>()
        windows = windows.enumerated().map { index, w in
            guard seen.insert(w.id).inserted else {
                return QuotaWindow(id: "\(w.id):\(index)", label: w.label,
                    remaining: w.remaining, resetAt: w.resetAt, minutes: w.minutes)
            }
            return w
        }
        return QuotaResult(windows: windows, ordinaryUsageAllowed: response.ordinaryUsageAllowed, credits: credits)
    }

    private static func extractCredits(from response: RateResponse,
                                       sortedSnapshots: [(String, RateSnapshot)]) -> CreditsSnapshot? {
        if let codex = response.rateLimitsByLimitId?["codex"]?.credits {
            return codex
        }
        if let primary = response.rateLimits?.credits {
            return primary
        }
        let others = sortedSnapshots.compactMap { $0.1.credits }
        return others.first(where: \.isAvailable) ?? others.first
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
    public var showCredits: Bool
    public init(showQuota: Bool = true, showCountdown: Bool = true,
                selectedIDs: Set<String>? = nil, showCredits: Bool = false) {
        self.showQuota = showQuota; self.showCountdown = showCountdown
        self.selectedIDs = selectedIDs; self.showCredits = showCredits
    }
    public func selects(_ window: QuotaWindow) -> Bool {
        selectedIDs?.contains(window.id) ?? window.isWeekly
    }
}

public enum QuotaDisplay {
    public static let maxCountdownSeconds: TimeInterval = 10 * 366 * 86_400

    public static func countdown(to reset: Date?, now: Date) -> String {
        guard let reset else { return "Reset unknown" }
        let seconds = reset.timeIntervalSince(now)
        guard seconds.isFinite else { return "Reset unknown" }
        guard seconds > 0 else { return "Reset pending" }
        guard seconds <= maxCountdownSeconds else { return "Reset unknown" }
        let total = Int(ceil(seconds / 60))
        let days = total / 1440, hours = total % 1440 / 60, minutes = total % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    public static func title(windows: [QuotaWindow], settings: DisplaySettings, now: Date,
                             stale: Bool, hasLoaded: Bool, loading: Bool, blocked: Bool = false,
                             compactSingleWindow: Bool = false, credits: CreditsSnapshot? = nil) -> String {
        guard settings.showQuota || settings.showCountdown else { return "" }
        let wantsCredits = settings.showCredits && settings.showQuota
        let wantsWindows = settings.selectedIDs?.isEmpty != true
        if !wantsWindows && !wantsCredits { return "" }
        guard hasLoaded else { return loading ? "Loading…" : "Unavailable" }
        let selected = wantsWindows ? windows.filter(settings.selects) : []
        let activeCredits = (wantsCredits && credits?.isAvailable == true) ? credits : nil
        // ordinaryUsageAllowed applies to included subscription windows, not to an available credits-only display.
        let showBlocked = blocked && (!selected.isEmpty || activeCredits == nil)
        let suffix = (showBlocked ? " · Restricted" : "") + (stale ? " · Stale" : "")
        guard !selected.isEmpty || activeCredits != nil else {
            if !wantsWindows && wantsCredits {
                return "Credits: Unavailable" + suffix
            }
            return (settings.selectedIDs == nil ? "Weekly: Unavailable" : "Selected window unavailable") + suffix
        }
        let totalItems = selected.count + (activeCredits == nil ? 0 : 1)
        var entries = selected.map { w in
            var pieces: [String] = []
            if settings.showQuota { pieces.append(w.percent) }
            if settings.showCountdown { pieces.append(countdown(to: w.resetAt, now: now)) }
            let values = pieces.joined(separator: " · ")
            return compactSingleWindow && totalItems == 1 ? values : "\(w.label): \(values)"
        }
        if let activeCredits {
            if totalItems == 1 {
                entries.append(compactSingleWindow ? activeCredits.compactMenuValue : "Credits: \(activeCredits.panelValue)")
            } else {
                entries.append("Credits: \(activeCredits.menuValue)")
            }
        }
        return entries.joined(separator: " | ") + suffix
    }

    public static func retryDelay(minutes: Int, failures: Int) -> TimeInterval {
        let base = Double([1, 5, 10, 15].contains(minutes) ? minutes : 1) * 60
        return min(3600, base * pow(2, Double(min(max(0, failures), 4))))
    }
}
