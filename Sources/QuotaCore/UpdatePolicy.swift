import Foundation

public struct UpdatePolicy {
    public static let feed = "https://github.com/bestdonger/QuotaBar/releases/latest/download/appcast.xml"
    public let isRelease: Bool
    public let isConfigured: Bool
    public let version: String
    public var enabled: Bool { isRelease && isConfigured }

    public init(info: [String: Any]) {
        isRelease = info["QBDistribution"] as? String == "release"
        isConfigured = info["SUFeedURL"] as? String == Self.feed
            && Data(base64Encoded: info["SUPublicEDKey"] as? String ?? "")?.count == 32
        let display = info["CFBundleShortVersionString"] as? String ?? "Development"
        let build = info["CFBundleVersion"] as? String ?? "unbundled"
        version = "\(display) (\(build))"
    }
}
