import AppKit
import Combine
import ServiceManagement
import QuotaCore

@MainActor
final class AppModel: ObservableObject {
    let updates = UpdateController()
    private let defaults: UserDefaults
    private let antigravityFiles: AntigravityFiles?
    @Published private(set) var antigravity: AntigravitySnapshot?
    @Published private var snapshotReadError: String?
    @Published private var collectorSessionError: String?
    var antigravityFileError: String? { snapshotReadError ?? collectorSessionError }
    @Published var antigravityIDs: Set<String> {
        didSet { defaults.set(antigravityIDs.sorted(), forKey: "selectedAntigravityWindows") }
    }
    private let fetchQuota: @Sendable (String) async throws -> QuotaResult
    @Published var windows: [QuotaWindow] = []
    @Published var lastUpdated: Date?
    @Published var now = Date()
    @Published var refreshing = false
    @Published var errorMessage: String?
    @Published var allowed: Bool?
    @Published var nextRefresh = Date()
    @Published var launchEnabled = false
    @Published var launchNeedsApproval = false
    @Published var launchError: String?
    @Published var showQuota: Bool { didSet { defaults.set(showQuota, forKey: "showQuota") } }
    @Published var showCountdown: Bool { didSet { defaults.set(showCountdown, forKey: "showCountdown") } }
    @Published var selectedIDs: Set<String>? { didSet { defaults.set(selectedIDs.map { Array($0).sorted() }, forKey: "selectedWindows") } }
    @Published var refreshMinutes: Int { didSet {
        defaults.set(refreshMinutes, forKey: "refreshMinutes")
        scheduleRefresh(after: Double(refreshMinutes) * 60)
        publishCollectorSession()
    } }
    @Published var codexPath: String { didSet {
        defaults.set(codexPath, forKey: "codexPath")
        if oldValue != codexPath { invalidateRefresh(clearSnapshot: true) }
    } }
    @Published private var needsFreshReading = false
    private var failures = 0
    private var timer: Timer?
    private var refreshTimer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var executablePanel: NSOpenPanel?
    private var requestVersion = 0
    private var pendingRefresh = false

    init(defaults: UserDefaults = .standard, snapshotDirectory: URL? = nil,
         fetchQuota: @escaping @Sendable (String) async throws -> QuotaResult = { path in
             try await Task.detached(priority: .utility) { try CodexClient.fetch(executable: path) }.value
         }) {
        self.defaults = defaults
        antigravityFiles = snapshotDirectory.map { AntigravityFiles(directory: $0) }
        self.fetchQuota = fetchQuota
        defaults.register(defaults: ["showQuota": true, "showCountdown": true, "refreshMinutes": 1])
        showQuota = defaults.bool(forKey: "showQuota")
        showCountdown = defaults.bool(forKey: "showCountdown")
        selectedIDs = defaults.stringArray(forKey: "selectedWindows").map(Set.init)
        antigravityIDs = Set(defaults.stringArray(forKey: "selectedAntigravityWindows")
            ?? (defaults.stringArray(forKey: "selectedWindows") == [] ? [] : ["antigravity:gemini-weekly"]))
        let minutes = defaults.integer(forKey: "refreshMinutes")
        refreshMinutes = [1, 5, 10, 15].contains(minutes) ? minutes : 1
        codexPath = defaults.string(forKey: "codexPath") ?? ""
        updateLoginStatus()
    }

    var settings: DisplaySettings {
        DisplaySettings(showQuota: showQuota, showCountdown: showCountdown, selectedIDs: selectedIDs)
    }
    var stale: Bool {
        guard let lastUpdated else { return false }
        return needsFreshReading || errorMessage != nil
            || now.timeIntervalSince(lastUpdated) > Double(refreshMinutes) * 60 + 30
            || windows.contains { ($0.resetAt.map { $0 <= now }) ?? false }
    }
    var title: String { statusRows(compact: false).map(\.text).joined(separator: " | ") }

    func statusRows(compact: Bool) -> [StatusRow] {
        let codex = QuotaDisplay.title(windows: windows, settings: settings, now: now, stale: stale,
                           hasLoaded: lastUpdated != nil, loading: refreshing, blocked: allowed == false,
                           compactSingleWindow: compact)
        var rows = codex.isEmpty ? [] : [StatusRow(provider: .codex, text: codex)]
        guard let antigravity else { return rows }
        let display = DisplaySettings(showQuota: showQuota, showCountdown: showCountdown, selectedIDs: antigravityIDs)
        let extra = QuotaDisplay.title(windows: antigravity.windows, settings: display, now: now,
                                       stale: antigravityStale, hasLoaded: true, loading: false, compactSingleWindow: compact)
        if !extra.isEmpty { rows.append(StatusRow(provider: .antigravity, text: extra)) }
        return rows
    }
    var antigravityStale: Bool {
        guard let antigravity else { return false }
        return antigravityFileError != nil || now.timeIntervalSince(antigravity.capturedAt) > Double(refreshMinutes) * 60 + 30
            || antigravity.windows.contains { ($0.resetAt.map { $0 <= now }) ?? false }
    }
    func readAntigravity() {
        guard let antigravityFiles else { return }
        do {
            let reading = try AntigravitySnapshot.read(from: antigravityFiles.directory)
            if antigravity != reading { antigravity = reading; now = Date() }
            if snapshotReadError != nil { snapshotReadError = nil }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            if antigravity != nil { antigravity = nil }
            if snapshotReadError != nil { snapshotReadError = nil }
        } catch {
            snapshotReadError = "Could not read the Antigravity snapshot."
        }
    }
    private func publishCollectorSession(woke: Bool = false) {
        do {
            try antigravityFiles?.publish(minutes: refreshMinutes, woke: woke)
            collectorSessionError = nil
        } catch { collectorSessionError = "Could not notify the personal collector." }
    }
    var executable: String? { CodexClient.locate(override: codexPath) }

    func start() {
        guard timer == nil else { return }
        do {
            try antigravityFiles?.start(minutes: refreshMinutes) { [weak self] in self?.readAntigravity() }
        } catch { collectorSessionError = "Could not watch the Antigravity snapshot folder." }
        let displayTimer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        RunLoop.main.add(displayTimer, forMode: .common)
        timer = displayTimer
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleWake() }
        }
        refresh()
    }

    func handleWake() {
        publishCollectorSession(woke: true)
        readAntigravity()
        invalidateRefresh(clearSnapshot: false)
    }

    private func invalidateRefresh(clearSnapshot: Bool) {
        requestVersion += 1
        needsFreshReading = true
        now = Date()
        if clearSnapshot {
            windows = []
            allowed = nil
            lastUpdated = nil
            errorMessage = nil
            failures = 0
        }
        if refreshing { pendingRefresh = true }
        else { refresh() }
    }

    private func scheduleRefresh(after delay: TimeInterval) {
        refreshTimer?.invalidate()
        nextRefresh = Date().addingTimeInterval(delay)
        let scheduled = Timer(fire: nextRefresh, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(scheduled, forMode: .common)
        refreshTimer = scheduled
    }

    // Internal visibility allows regression checks without making an account request.
    var scheduledRefreshDate: Date? { refreshTimer?.fireDate }

    func stop() {
        antigravityFiles?.stop()
        timer?.invalidate(); timer = nil
        refreshTimer?.invalidate(); refreshTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        requestVersion += 1
        pendingRefresh = false
    }

    func refresh() {
        readAntigravity()
        guard !refreshing else { return }
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshing = true
        now = Date()
        let path = executable
        let version = requestVersion
        Task {
            let response: Result<QuotaResult, Error>
            do {
                guard let path else { throw QuotaError.missingCodex }
                response = .success(try await fetchQuota(path))
            } catch {
                response = .failure(error)
            }
            // A source change or wake invalidates both late successes and late failures.
            guard version == requestVersion else {
                refreshing = false
                if pendingRefresh {
                    pendingRefresh = false
                    refresh()
                }
                return
            }
            switch response {
            case .success(let result):
                windows = result.windows
                allowed = result.ordinaryUsageAllowed
                lastUpdated = Date()
                errorMessage = nil
                needsFreshReading = false
                failures = 0
            case .failure(let error):
                failures += 1
                errorMessage = (error as? QuotaError)?.localizedDescription
                    ?? "Could not read Codex quota. Verify the executable and your subscription sign-in."
            }
            now = Date()
            refreshing = false
            scheduleRefresh(after: QuotaDisplay.retryDelay(minutes: refreshMinutes, failures: failures))
        }
    }

    func select(_ window: QuotaWindow, enabled: Bool) {
        // Persist the independent Antigravity choice when changing a legacy Codex selection.
        defaults.set(antigravityIDs.sorted(), forKey: "selectedAntigravityWindows")
        var ids = selectedIDs ?? Set(windows.filter(\.isWeekly).map(\.id))
        if enabled { ids.insert(window.id) } else { ids.remove(window.id) }
        selectedIDs = ids
    }

    func updateLoginStatus() {
        launchEnabled = SMAppService.mainApp.status == .enabled
        launchNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchError = nil
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            launchError = "Could not update Launch at Login. Keep QuotaBar in a stable location and check System Settings → General → Login Items."
        }
        updateLoginStatus()
    }

    func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose Codex executable"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")
        guard executablePanel == nil else { return }
        executablePanel = panel
        panel.begin { [weak self] response in
            guard let self else { return }
            self.executablePanel = nil
            if response == .OK, let url = panel.url {
                self.codexPath = url.path
                self.refresh()
            }
        }
    }
}
