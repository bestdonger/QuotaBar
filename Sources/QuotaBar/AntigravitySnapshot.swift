import Foundation
import QuotaCore

struct AntigravitySnapshot: Decodable, Equatable {
    let capturedAt: Date
    let groups: [Group]

    struct Group: Decodable, Equatable {
        let name: String
        let buckets: [Bucket]

        func window(for bucket: Bucket) -> QuotaWindow? {
            guard bucket.disabled != true, let fraction = bucket.remainingFraction else { return nil }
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

    struct Bucket: Decodable, Equatable {
        let id: String
        let name: String
        let window: String
        let remainingFraction: Double?
        let remainingAmount: Double?
        let disabled: Bool?
        let resetAt: Date?
    }

    var windows: [QuotaWindow] { groups.flatMap { group in group.buckets.compactMap(group.window(for:)) } }

    static func read(from directory: URL) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let snapshot = try decoder.decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent("antigravity-quota.json")))
        guard snapshot.groups.flatMap(\.buckets).compactMap(\.remainingFraction).allSatisfy((0...1).contains) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot
    }
}

/// Publishes the app lifecycle to the personal scheduler. Only the scheduler writes quota.
@MainActor
final class AntigravityFiles {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/QuotaBar", isDirectory: true)
    let directory: URL
    private let session = UUID()
    private var wake = 0
    private var source: DispatchSourceFileSystemObject?
    private var sessionURL: URL { directory.appendingPathComponent("collector-session.json") }

    init(directory: URL) { self.directory = directory }

    func start(minutes: Int, onChange: @escaping @MainActor () -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        watch.setEventHandler { onChange() }
        watch.setCancelHandler { close(descriptor) }
        source = watch
        watch.resume()
        try publish(minutes: minutes)
    }

    func publish(minutes: Int, woke: Bool = false) throws {
        guard source != nil else { return }
        if woke { wake += 1 }
        let state: [String: Any] = ["session": session.uuidString, "pid": ProcessInfo.processInfo.processIdentifier,
                                    "minutes": minutes, "wake": wake]
        try JSONSerialization.data(withJSONObject: state).write(to: sessionURL, options: .atomic)
    }

    func stop() {
        guard let source else { return }
        source.cancel()
        self.source = nil
        if let data = try? Data(contentsOf: sessionURL),
           let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           state["session"] as? String == session.uuidString {
            try? FileManager.default.removeItem(at: sessionURL)
        }
    }
}
