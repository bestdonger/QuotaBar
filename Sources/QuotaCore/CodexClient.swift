import Foundation
import Darwin

public struct QuotaResult: Sendable {
    public let windows: [QuotaWindow]
    public let ordinaryUsageAllowed: Bool?
    public let credits: CreditsSnapshot?

    public init(windows: [QuotaWindow], ordinaryUsageAllowed: Bool? = nil, credits: CreditsSnapshot? = nil) {
        self.windows = windows
        self.ordinaryUsageAllowed = ordinaryUsageAllowed
        self.credits = credits
    }
}

/// One short-lived, read-only app-server connection per refresh. Never sends a model turn.
public enum CodexClient {
    public static func locate(override: String = "") -> String? {
        if !override.isEmpty {
            let path = NSString(string: override).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let directories = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return directories.map { $0 + "/codex" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func fetch(executable: String, timeout: TimeInterval = 30) throws -> QuotaResult {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = input
        process.standardOutput = output
        // Server logs may contain private paths or auth metadata. Do not collect or display them.
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        process.environment = environment
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            let end = ProcessInfo.processInfo.systemUptime + 1
            while process.isRunning && ProcessInfo.processInfo.systemUptime < end { usleep(10_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? output.fileHandleForReading.close()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = Data()
        func send(_ message: [String: Any]) throws {
            guard process.isRunning else { throw QuotaError.serverExited }
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        func receive(id: Int) throws -> Data {
            while ProcessInfo.processInfo.systemUptime < deadline {
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer[..<newline]
                    buffer.removeSubrange(...newline)
                    guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    guard message["id"] as? Int == id else { continue }
                    if let error = message["error"] as? [String: Any] {
                        // Classify internally; never propagate arbitrary server error text into UI/logs.
                        let text = (error["message"] as? String ?? "").lowercased()
                        if text.contains("401") || text.contains("authentication") || text.contains("sign in") || text.contains("unauthorized") {
                            throw QuotaError.authentication
                        }
                        if text.contains("429") || text.contains("too many") { throw QuotaError.rateLimited }
                        throw QuotaError.unavailable
                    }
                    guard let result = message["result"], !(result is NSNull) else { throw QuotaError.invalidResponse }
                    return try JSONSerialization.data(withJSONObject: result)
                }
                var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 100)
                if ready < 0 { if errno == EINTR { continue }; throw QuotaError.serverExited }
                if ready > 0 {
                    var bytes = [UInt8](repeating: 0, count: 16384)
                    let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
                    guard count > 0 else { throw QuotaError.serverExited }
                    buffer.append(contentsOf: bytes.prefix(count))
                    guard buffer.count < 4 * 1024 * 1024 else { throw QuotaError.invalidResponse }
                }
            }
            throw QuotaError.timeout
        }
        try send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "quotabar", "title": "QuotaBar", "version": "0.1.0"],
            "capabilities": ["experimentalApi": false]
        ]])
        _ = try receive(id: 1)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "account/rateLimits/read"])
        return try QuotaWindow.parse(receive(id: 2))
    }
}
