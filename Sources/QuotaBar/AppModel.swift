import AppKit
import Combine
import Darwin
import ServiceManagement
import QuotaCore

@MainActor
final class AppModel: ObservableObject {
    let updates = UpdateController()
    private let defaults: UserDefaults
    private let cacheDirectory: URL?
    private let locateCodex: @Sendable (String) -> String?
    private let fetchQuota: @Sendable (String) async throws -> QuotaResult
    private let locateAgyCandidates: @Sendable (String?) -> [String]
    private let legacyAgyPlistURL: URL?
    private let fetchAntigravityCandidates: @Sendable ([String]) async throws -> (reading: AntigravityReading, executable: String)
    let antigravityGate = AntigravityClient.RunGate()
    private let terminateAntigravity: @Sendable () -> Void

    @Published var windows: [QuotaWindow] = []
    @Published var credits: CreditsSnapshot?
    @Published var lastUpdated: Date?
    @Published var now = Date()
    @Published var refreshing = false
    @Published var errorMessage: String?
    @Published var allowed: Bool?
    @Published var nextRefresh = Date()

    @Published var antigravity: AntigravityReading?
    @Published var antigravityRefreshing = false
    @Published var antigravityError: String?
    @Published private var resolvedAgyExecutable: String?

    @Published var launchEnabled = false
    @Published var launchNeedsApproval = false
    @Published var launchError: String?
    @Published var showQuota: Bool { didSet { defaults.set(showQuota, forKey: "showQuota") } }
    @Published var showCountdown: Bool { didSet { defaults.set(showCountdown, forKey: "showCountdown") } }
    @Published var selectedIDs: Set<String>? { didSet { defaults.set(selectedIDs.map { Array($0).sorted() }, forKey: "selectedWindows") } }
    @Published var showCodexCredits: Bool { didSet { defaults.set(showCodexCredits, forKey: "showCodexCredits") } }
    @Published var antigravityIDs: Set<String> {
        didSet { defaults.set(antigravityIDs.sorted(), forKey: "selectedAntigravityWindows") }
    }
    @Published var refreshMinutes: Int { didSet {
        defaults.set(refreshMinutes, forKey: "refreshMinutes")
        scheduleRefresh(after: Double(refreshMinutes) * 60)
    } }
    @Published var codexPath: String { didSet {
        defaults.set(codexPath, forKey: "codexPath")
        if oldValue != codexPath { invalidateRefresh(clearSnapshot: true) }
    } }
    @Published var agyPath: String { didSet {
        let wasSaved = hasSavedAgyPath
        hasSavedAgyPath = true
        defaults.set(agyPath, forKey: "agyPath")
        if migratedLegacyAgyPath != nil {
            migratedLegacyAgyPath = nil
            defaults.removeObject(forKey: "migratedLegacyAgyPath")
        }
        let effectiveSourceChanged = oldValue != agyPath || (!wasSaved && agyPath.isEmpty)
        if effectiveSourceChanged {
            antigravityRequestVersion.advance()
            resolvedAgyExecutable = nil
            antigravityError = nil
            antigravityErrorAt = nil
        }
    } }

    private final class AtomicVersion: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func current() -> Int { lock.lock(); defer { lock.unlock() }; return value }
        func advance() { lock.lock(); value += 1; lock.unlock() }
        func commitIfCurrent(_ expected: Int, _ body: () throws -> Void) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard value == expected else { return false }
            try body()
            return true
        }
    }

    @Published private var needsFreshReading = false
    @Published private var migratedLegacyAgyPath: String?
    private var hasSavedAgyPath = false
    private var antigravityHasUnsavedReading = false
    private var antigravityErrorAt: Date?
    private var failures = 0
    private var timer: Timer?
    private var refreshTimer: Timer?
    private var cacheWatchSource: DispatchSourceFileSystemObject?
    private var wakeObserver: NSObjectProtocol?
    private var executablePanel: NSOpenPanel?
    private var requestVersion = 0
    private var pendingRefresh = false
    private let antigravityRequestVersion = AtomicVersion()

    init(defaults: UserDefaults = .standard,
         cacheDirectory: URL? = nil,
         locateCodex: @escaping @Sendable (String) -> String? = { CodexClient.locate(override: $0) },
         fetchQuota: @escaping @Sendable (String) async throws -> QuotaResult = { path in
             try await Task.detached(priority: .utility) { try CodexClient.fetch(executable: path) }.value
         },
         locateAgy: (@Sendable (String) -> String?)? = nil,
         locateAgyCandidates: (@Sendable (String?) -> [String])? = nil,
         fetchAntigravity: (@Sendable (String) async throws -> AntigravityReading)? = nil,
         terminateAntigravity: (@Sendable () -> Void)? = nil,
         legacyAgyPlist: URL? = nil) {
        self.defaults = defaults
        self.cacheDirectory = cacheDirectory
        self.locateCodex = locateCodex
        self.fetchQuota = fetchQuota
        let effectivePlist = legacyAgyPlist ?? ((locateAgy == nil && locateAgyCandidates == nil) ? AntigravityClient.defaultLegacyCollectorPlist : nil)
        self.legacyAgyPlistURL = effectivePlist
        if let locateAgyCandidates {
            self.locateAgyCandidates = locateAgyCandidates
        } else if let locateAgy {
            self.locateAgyCandidates = { override in
                var list = locateAgy(override ?? "").map { [$0] } ?? []
                if override == nil, let effectivePlist,
                   let legacy = AntigravityClient.legacyCollectorExecutable(plistURL: effectivePlist),
                   !list.contains(legacy) {
                    list.append(legacy)
                }
                return list
            }
        } else {
            self.locateAgyCandidates = { AntigravityClient.locateCandidates(override: $0, legacyPlistURL: effectivePlist) }
        }
        let gate = self.antigravityGate
        if let fetchAntigravity {
            self.fetchAntigravityCandidates = { candidates in
                guard let first = candidates.first else { throw AntigravityError.missingAgy }
                return (try await fetchAntigravity(first), first)
            }
        } else {
            self.fetchAntigravityCandidates = { candidates in
                try await Task.detached(priority: .utility) {
                    try AntigravityClient.fetch(candidates: candidates, gate: gate)
                }.value
            }
        }
        self.terminateAntigravity = terminateAntigravity ?? {
            gate.terminateAll(preventFutureLaunches: true)
        }
        defaults.register(defaults: ["showQuota": true, "showCountdown": true, "showCodexCredits": false, "refreshMinutes": 1])
        showQuota = defaults.bool(forKey: "showQuota")
        showCountdown = defaults.bool(forKey: "showCountdown")
        showCodexCredits = defaults.bool(forKey: "showCodexCredits")
        selectedIDs = defaults.stringArray(forKey: "selectedWindows").map(Set.init)
        antigravityIDs = Set(defaults.stringArray(forKey: "selectedAntigravityWindows")
            ?? (defaults.stringArray(forKey: "selectedWindows") == [] ? [] : ["antigravity:gemini-weekly"]))
        let minutes = defaults.integer(forKey: "refreshMinutes")
        refreshMinutes = [1, 5, 10, 15].contains(minutes) ? minutes : 1
        codexPath = defaults.string(forKey: "codexPath") ?? ""
        if let savedAgy = defaults.string(forKey: "agyPath") {
            hasSavedAgyPath = true
            agyPath = savedAgy
            migratedLegacyAgyPath = nil
        } else {
            hasSavedAgyPath = false
            agyPath = ""
            migratedLegacyAgyPath = defaults.string(forKey: "migratedLegacyAgyPath")
        }
        updateLoginStatus()
    }

    var settings: DisplaySettings {
        DisplaySettings(showQuota: showQuota, showCountdown: showCountdown,
                        selectedIDs: selectedIDs, showCredits: showCodexCredits)
    }

    private var refreshStaleSeconds: TimeInterval {
        Double(refreshMinutes) * 60 + 30
    }

    private var antigravityStaleSeconds: TimeInterval {
        max(300, refreshStaleSeconds)
    }

    private var codexRefreshStale: Bool {
        guard let lastUpdated else { return false }
        return needsFreshReading || errorMessage != nil
            || now.timeIntervalSince(lastUpdated) > refreshStaleSeconds
    }

    var stale: Bool {
        guard lastUpdated != nil else { return false }
        return codexRefreshStale || windows.contains { ($0.resetAt.map { $0 <= now }) ?? false }
    }

    private var antigravityBaseStale: Bool {
        guard let antigravity else { return false }
        // Cached statusLine readings stay fresh for at least 5 minutes and expand with longer
        // refresh intervals (refreshMinutes * 60 + 30s); future-dated captures (e.g. after a
        // backward clock jump) are also treated as stale.
        // A manual CLI error only marks readings stale if they predate the failed request.
        let age = now.timeIntervalSince(antigravity.capturedAt)
        let errorMakesStale: Bool
        if antigravityError == nil || antigravityError == Self.cacheSaveErrorMessage {
            errorMakesStale = false
        } else if let errorAt = antigravityErrorAt {
            errorMakesStale = antigravity.capturedAt < errorAt
        } else {
            errorMakesStale = true
        }
        return errorMakesStale
            || age > antigravityStaleSeconds
            || age < -AntigravityCache.maxFutureSkewSeconds
    }

    var antigravityStale: Bool {
        guard let antigravity else { return false }
        let displayedResetElapsed = antigravity.groups.flatMap(\.buckets).contains { bucket in
            !bucket.disabled
                && (bucket.remainingFraction != nil || bucket.remainingAmount != nil)
                && (bucket.resetAt.map { $0 <= now } ?? false)
        }
        return antigravityBaseStale || displayedResetElapsed
    }

    private var antigravityMenuBarStale: Bool {
        guard let antigravity else { return false }
        let selectedResetElapsed = antigravity.windows.contains { window in
            antigravityIDs.contains(window.id) && (window.resetAt.map { $0 <= now } ?? false)
        }
        return antigravityBaseStale || selectedResetElapsed
    }

    var title: String { statusRows(compact: false).map(\.text).joined(separator: " | ") }

    func statusRows(compact: Bool) -> [StatusRow] {
        let displayedWindows = settings.selectedIDs?.isEmpty == true ? [] : windows.filter(settings.selects)
        let creditsOnlyRow = displayedWindows.isEmpty
            && settings.showCredits && settings.showQuota && credits?.isAvailable == true
        let codex = QuotaDisplay.title(windows: windows, settings: settings, now: now,
                           stale: creditsOnlyRow ? codexRefreshStale : stale,
                           hasLoaded: lastUpdated != nil, loading: refreshing, blocked: allowed == false,
                           compactSingleWindow: compact, credits: credits)
        var rows = codex.isEmpty ? [] : [StatusRow(provider: .codex, text: codex)]
        guard let antigravity else { return rows }
        let display = DisplaySettings(showQuota: showQuota, showCountdown: showCountdown, selectedIDs: antigravityIDs)
        let extra = QuotaDisplay.title(windows: antigravity.windows, settings: display, now: now,
                                       stale: antigravityMenuBarStale, hasLoaded: true, loading: false, compactSingleWindow: compact)
        if !extra.isEmpty { rows.append(StatusRow(provider: .antigravity, text: extra)) }
        return rows
    }

    private var agyLookupOverride: String? { hasSavedAgyPath ? agyPath : nil }
    var executable: String? { locateCodex(codexPath) }
    private func resolvedAgyCandidates() -> [String] {
        var candidates = locateAgyCandidates(agyLookupOverride)
        if !hasSavedAgyPath, let legacy = migratedLegacyAgyPath, !legacy.isEmpty {
            let expanded = NSString(string: legacy).expandingTildeInPath
            let normalized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            if FileManager.default.isExecutableFile(atPath: normalized) {
                let canonical = URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path
                candidates.removeAll { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == canonical }
                candidates.insert(normalized, at: 0)
            }
        }
        return candidates
    }
    var agyExecutable: String? {
        let candidates = resolvedAgyCandidates()
        if let resolved = resolvedAgyExecutable, candidates.contains(resolved) {
            return resolved
        }
        return candidates.first
    }

    func start() {
        guard timer == nil else { return }
        antigravityGate.reopen()
        migrateLegacyAgyPathIfNeeded()
        startAntigravityCacheWatch()
        readAntigravityCache()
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

    private func startAntigravityCacheWatch() {
        guard cacheWatchSource == nil, let directory = cacheDirectory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let descriptor = Darwin.open(directory.path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else { return }
            let watch = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main
            )
            watch.setEventHandler { [weak self] in
                guard let self else { return }
                let flags = watch.data
                if flags.contains(.delete) || flags.contains(.rename) {
                    self.cacheWatchSource?.cancel()
                    self.cacheWatchSource = nil
                    self.startAntigravityCacheWatch()
                }
                self.readAntigravityCache()
            }
            watch.setCancelHandler { Darwin.close(descriptor) }
            cacheWatchSource = watch
            watch.resume()
        } catch {
            // Cache folder watch is best-effort; panel open and Refresh also re-read the cache.
        }
    }

    private static let cacheReadErrorMessage = "Could not read the cached Antigravity quota."
    private static let cacheSaveErrorMessage = "Updated Antigravity quota, but could not save it to the local cache."

    private func migrateLegacyAgyPathIfNeeded() {
        guard !hasSavedAgyPath, migratedLegacyAgyPath == nil, let plist = legacyAgyPlistURL,
              let legacy = AntigravityClient.legacyCollectorExecutable(plistURL: plist),
              locateAgyCandidates("").first != legacy else { return }
        migratedLegacyAgyPath = legacy
        defaults.set(legacy, forKey: "migratedLegacyAgyPath")
    }

    func readAntigravityCache() {
        guard let directory = cacheDirectory else { return }
        do {
            let reading = try AntigravityCache.read(from: directory)
            let currentNow = Date()
            if let current = antigravity,
               AntigravityCache.isNewer(current, than: reading, now: currentNow) {
                // Never overwrite a legitimately newer in-memory reading with an older on-disk cache.
                return
            }
            antigravityHasUnsavedReading = false
            if antigravity != reading {
                antigravity = reading
                antigravityError = nil
                antigravityErrorAt = nil
                now = currentNow
            } else if antigravityError == Self.cacheReadErrorMessage || antigravityError == Self.cacheSaveErrorMessage {
                antigravityError = nil
                antigravityErrorAt = nil
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            if !antigravityHasUnsavedReading, antigravity != nil {
                antigravity = nil
            }
            if antigravityError == Self.cacheReadErrorMessage {
                antigravityError = nil
                antigravityErrorAt = nil
            }
        } catch {
            if !antigravityHasUnsavedReading {
                antigravityError = Self.cacheReadErrorMessage
                antigravityErrorAt = nil
            }
        }
    }

    func handleWake() {
        readAntigravityCache()
        invalidateRefresh(clearSnapshot: false)
    }

    private func invalidateRefresh(clearSnapshot: Bool) {
        requestVersion += 1
        needsFreshReading = true
        now = Date()
        if clearSnapshot {
            windows = []
            credits = nil
            allowed = nil
            lastUpdated = nil
            errorMessage = nil
            failures = 0
        }
        if refreshing { pendingRefresh = true }
        else { refreshCodex() }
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
        cacheWatchSource?.cancel(); cacheWatchSource = nil
        timer?.invalidate(); timer = nil
        refreshTimer?.invalidate(); refreshTimer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        requestVersion += 1
        pendingRefresh = false
        antigravityRequestVersion.advance()
        antigravityGate.terminateAll(preventFutureLaunches: true)
        terminateAntigravity()
    }

    /// Refreshes Codex live and re-reads the local Antigravity statusLine cache without launching `agy`.
    func refresh() {
        readAntigravityCache()
        refreshCodex()
    }

    func refreshCodex() {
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
                    refreshCodex()
                }
                return
            }
            switch response {
            case .success(let result):
                windows = result.windows
                credits = result.credits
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

    /// Manual-only `agy usage --json` fetch invoked explicitly from Settings. Never scheduled in the background.
    func refreshAntigravityManually() {
        guard !antigravityRefreshing else { return }
        antigravityGate.reopen()
        let candidates = resolvedAgyCandidates()
        antigravityRefreshing = true
        let requestStartedAt = Date()
        now = requestStartedAt
        let versionBox = antigravityRequestVersion
        let version = versionBox.current()
        let directory = cacheDirectory
        Task {
            let response: Result<(reading: AntigravityReading, executable: String), Error>
            do {
                guard !candidates.isEmpty else { throw AntigravityError.missingAgy }
                response = .success(try await fetchAntigravityCandidates(candidates))
            } catch {
                response = .failure(error)
            }
            guard version == versionBox.current() else {
                antigravityRefreshing = false
                return
            }
            switch response {
            case .success(let outcome):
                resolvedAgyExecutable = outcome.executable
                let currentNow = Date()
                // Save to disk off the main actor so lock contention never stalls the menu bar or Settings UI,
                // and verify request validity right before committing so invalidated reads never reach disk.
                enum CacheSaveOutcome: Sendable {
                    case skippedNoDirectory
                    case cancelled
                    case saved
                    case superseded(AntigravityReading?)
                    case failed
                }
                let saveOutcome: CacheSaveOutcome
                if let directory {
                    let readingToSave = outcome.reading
                    saveOutcome = await Task.detached(priority: .utility) {
                        do {
                            let wrote = try AntigravityCache.write(
                                readingToSave, to: directory, now: currentNow,
                                shouldContinue: { versionBox.current() == version },
                                commit: { try versionBox.commitIfCurrent(version, $0) }
                            )
                            if versionBox.current() != version { return .cancelled }
                            if wrote { return .saved }
                            return .superseded(try? AntigravityCache.read(from: directory))
                        } catch is CancellationError {
                            return .cancelled
                        } catch {
                            return .failed
                        }
                    }.value
                } else {
                    saveOutcome = .skippedNoDirectory
                }
                guard version == versionBox.current() else {
                    antigravityRefreshing = false
                    return
                }
                var saveError: String?
                switch saveOutcome {
                case .cancelled:
                    antigravityRefreshing = false
                    return
                case .skippedNoDirectory, .saved:
                    if antigravity.map({ !AntigravityCache.isNewer($0, than: outcome.reading, now: currentNow) }) ?? true {
                        antigravity = outcome.reading
                        antigravityHasUnsavedReading = false
                    }
                case .superseded(let cached):
                    if let cached, AntigravityCache.isNewer(cached, than: outcome.reading, now: currentNow) {
                        if antigravity.map({ !AntigravityCache.isNewer($0, than: cached, now: currentNow) }) ?? true {
                            antigravity = cached
                            antigravityHasUnsavedReading = false
                        }
                    } else if antigravity.map({ !AntigravityCache.isNewer($0, than: outcome.reading, now: currentNow) }) ?? true {
                        antigravity = outcome.reading
                        antigravityHasUnsavedReading = false
                    }
                case .failed:
                    if antigravity.map({ !AntigravityCache.isNewer($0, than: outcome.reading, now: currentNow) }) ?? true {
                        antigravity = outcome.reading
                        antigravityHasUnsavedReading = true
                    }
                    saveError = Self.cacheSaveErrorMessage
                }
                migrateLegacyAgyPathIfNeeded()
                antigravityError = saveError
                antigravityErrorAt = nil
            case .failure(let error):
                antigravityError = (error as? AntigravityError)?.localizedDescription
                    ?? "Could not read Antigravity quota. Verify agy 1.5.22+ and your sign-in."
                antigravityErrorAt = requestStartedAt
            }
            now = Date()
            antigravityRefreshing = false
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
        openExecutablePanel(title: "Choose Codex executable") { [weak self] path in
            guard let self else { return }
            let unchanged = self.codexPath == path
            self.codexPath = path
            if unchanged { self.refreshCodex() }
        }
    }

    func chooseAgyExecutable() {
        openExecutablePanel(title: "Choose Antigravity (agy) executable") { [weak self] path in
            guard let self else { return }
            self.agyPath = path
        }
    }

    private func openExecutablePanel(title: String, onSelect: @escaping @MainActor (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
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
                onSelect(url.path)
            }
        }
    }
}
