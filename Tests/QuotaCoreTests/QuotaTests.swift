import Foundation
import CoreGraphics
import QuotaCore
import Darwin

final class QuotaTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private func parse(_ json: String) throws -> [QuotaWindow] {
        try QuotaWindow.parse(Data(json.utf8)).windows
    }
    private func window(minutes: Int = 10080, remaining: Double = 83, reset: Date? = nil) -> QuotaWindow {
        QuotaWindow(id: "codex:\(minutes)", label: minutes == 10080 ? "Weekly" : "5h",
                    remaining: remaining, resetAt: reset, minutes: minutes)
    }

    func testActualWeeklyShapeAndMapDeduplication() throws {
        let json = """
        {"rateLimits":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080,"resetsAt":1800000000}},
         "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":17,"windowDurationMins":10080,"resetsAt":1800000000},"secondary":null}}}
        """
        let windows = try parse(json)
        expectEqual(windows.count, 1)
        expectEqual(windows[0].label, "Weekly")
        expectEqual(windows[0].percent, "83%")
        expectEqual(windows[0].id, "codex:10080")
    }

    func testLegacyAndMultipleWindows() throws {
        let windows = try parse("""
        {"rateLimits":{"primary":{"usedPercent":10.5,"windowDurationMins":300,"resetsAt":null},
         "secondary":{"usedPercent":70,"windowDurationMins":10080,"resetsAt":1800000000}}}
        """)
        expectEqual(windows.count, 2)
        expectEqual(windows[0].remaining, 89.5)
        expectFalse(DisplaySettings().selects(windows[0]))
        expectTrue(DisplaySettings().selects(windows[1]))
        expectNil(windows[0].resetAt)
    }

    func testMalformedAndEmptyResponsesFailRatherThanZero() {
        for json in ["{}", "{", "{\"rateLimits\":{\"primary\":{\"usedPercent\":101}}}",
                     "{\"rateLimits\":{\"primary\":{\"usedPercent\":-1}}}",
                     "{\"rateLimits\":{\"primary\":{\"windowDurationMins\":10080}}}"] {
            expectThrows(try parse(json), json)
        }
    }

    func testBoundaryPercentages() throws {
        let windows = try parse("""
        {"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300},"secondary":{"usedPercent":0,"windowDurationMins":10080}}}
        """)
        expectEqual(windows.map(\.percent), ["0%", "100%"])
    }

    func testUnknownDurationAndMultipleBuckets() throws {
        let windows = try parse("""
        {"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":10}},"review":{"limitName":"Review","primary":{"usedPercent":20,"windowDurationMins":60}}}}
        """)
        expectEqual(windows.map(\.label), ["Primary", "Review · 1h"])
        expectFalse(windows.contains { DisplaySettings().selects($0) })
    }

    func testCountdownBoundaries() {
        expectEqual(QuotaDisplay.countdown(to: nil, now: now), "Reset unknown")
        expectEqual(QuotaDisplay.countdown(to: now, now: now), "Reset pending")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(-100), now: now), "Reset pending")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(1), now: now), "1m")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(3660), now: now), "1h 1m")
        expectEqual(QuotaDisplay.countdown(to: now.addingTimeInterval(270000), now: now), "3d 3h")
    }

    func testTitleTogglesAndStale() {
        let w = window(reset: now.addingTimeInterval(3600))
        func title(_ settings: DisplaySettings, stale: Bool = false) -> String {
            QuotaDisplay.title(windows: [w], settings: settings, now: now, stale: stale, hasLoaded: true, loading: false)
        }
        expectEqual(title(DisplaySettings()), "Weekly: 83% · 1h 0m")
        expectEqual(title(DisplaySettings(showCountdown: false), stale: true), "Weekly: 83% · Stale")
        expectEqual(title(DisplaySettings(showQuota: false)), "Weekly: 1h 0m")
        expectEqual(title(DisplaySettings(showQuota: false, showCountdown: false)), "")
        expectEqual(title(DisplaySettings(selectedIDs: [])), "")
    }

    func testUnavailableDoesNotInventWeekly() {
        expectEqual(QuotaDisplay.title(windows: [window(minutes: 300)], settings: DisplaySettings(),
                                          now: now, stale: false, hasLoaded: true, loading: false), "Weekly: Unavailable")
        expectEqual(QuotaDisplay.title(windows: [], settings: DisplaySettings(), now: now,
                                          stale: false, hasLoaded: false, loading: false), "Unavailable")
        expectEqual(QuotaDisplay.title(windows: [], settings: DisplaySettings(), now: now,
                                          stale: false, hasLoaded: false, loading: true), "Loading…")
    }

    func testUnavailableStillReportsStaleAndRestriction() {
        let missing = QuotaDisplay.title(windows: [window(minutes: 300)], settings: DisplaySettings(),
            now: now, stale: true, hasLoaded: true, loading: false, blocked: true)
        expectEqual(missing, "Weekly: Unavailable · Restricted · Stale")
        expectEqual(QuotaDisplay.title(windows: [window()], settings: DisplaySettings(selectedIDs: ["missing"]),
            now: now, stale: true, hasLoaded: true, loading: false), "Selected window unavailable · Stale")
        expectEqual(QuotaDisplay.title(windows: [window()], settings: DisplaySettings(selectedIDs: []),
            now: now, stale: true, hasLoaded: true, loading: false, blocked: true), "")
    }

    func testRestrictionIsNotInferredFromPercentage() throws {
        let result = try QuotaWindow.parse(Data("""
        {"ordinaryUsageAllowed":false,"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":10080}}}
        """.utf8))
        expectEqual(result.allowed, false)
        expectTrue(QuotaDisplay.title(windows: result.windows, settings: DisplaySettings(), now: now,
                                         stale: false, hasLoaded: true, loading: false, blocked: true).contains("Restricted"))
    }

    func testRetryBackoffIsBounded() {
        expectEqual(QuotaDisplay.retryDelay(minutes: 5, failures: 0), 300)
        expectEqual(QuotaDisplay.retryDelay(minutes: 5, failures: 1), 600)
        expectEqual(QuotaDisplay.retryDelay(minutes: 15, failures: 100), 3600)
        expectEqual(QuotaDisplay.retryDelay(minutes: 0, failures: 0), 60)
        expectEqual(QuotaDisplay.retryDelay(minutes: 1, failures: 0), 60)
        expectEqual(QuotaDisplay.retryDelay(minutes: 1, failures: 1), 120)
    }

    func testExplicitSelectionSurvivesSlotChange() throws {
        let one = try parse("{\"rateLimits\":{\"primary\":{\"usedPercent\":10,\"windowDurationMins\":10080}}}")
        let two = try parse("{\"rateLimits\":{\"secondary\":{\"usedPercent\":20,\"windowDurationMins\":10080}}}")
        expectEqual(one[0].id, two[0].id)
        expectTrue(DisplaySettings(selectedIDs: [one[0].id]).selects(two[0]))
    }

    func testNonMouseActivationFollowsButton() {
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                      CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        let point = WindowPlacement.activationPoint(isMouseEvent: false,
            mouseLocation: CGPoint(x: 2400, y: 1050), buttonFrame: CGRect(x: 1200, y: 876, width: 200, height: 24))
        expectEqual(point, CGPoint(x: 1300, y: 888))
        expectEqual(WindowPlacement.screenIndex(at: point, frames: frames), 0)
    }

    func testMouseActivationKeepsPhysicalScreen() {
        let point = WindowPlacement.activationPoint(isMouseEvent: true,
            mouseLocation: CGPoint(x: 2400, y: 1050), buttonFrame: CGRect(x: 1200, y: 876, width: 200, height: 24))
        expectEqual(point, CGPoint(x: 2400, y: 1050))
    }

    func testDisplaySelectionUsesGlobalCoordinates() {
        let frames = [CGRect(x: 0, y: 0, width: 1440, height: 900),
                      CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                      CGRect(x: 0, y: 900, width: 2560, height: 1440)]
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: -400, y: 1060), frames: frames), 1)
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: 2300, y: 2320), frames: frames), 2)
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: 900, y: 880), frames: frames), 0)
    }

    func testPanelClampsToClickedDisplay() {
        let visible = CGRect(x: -1920, y: 40, width: 1920, height: 1016)
        let frame = WindowPlacement.panel(size: CGSize(width: 380, height: 360),
            anchor: CGPoint(x: -5, y: 1070), visibleFrame: visible)
        expectTrue(visible.contains(frame))
        expectEqual(frame.maxX, -8)
        expectEqual(frame.maxY, visible.maxY - 8)
    }

    func testPanelTracksSwitchToAnotherDisplay() {
        let size = CGSize(width: 380, height: 360)
        let first = WindowPlacement.panel(size: size, anchor: CGPoint(x: 1200, y: 890),
            visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 836))
        let second = WindowPlacement.panel(size: size, anchor: CGPoint(x: 2500, y: 1070),
            visibleFrame: CGRect(x: 1440, y: 40, width: 1920, height: 1016))
        expectTrue(first.maxX < 1440)
        expectTrue(second.minX > 1440)
        expectEqual(second.midX, 2500)
    }

    func testSettingsCenterOnChosenScreen() {
        let visible = CGRect(x: -1920, y: 40, width: 1920, height: 1016)
        let frame = WindowPlacement.centered(size: CGSize(width: 500, height: 718), visibleFrame: visible)
        expectEqual(frame.midX, visible.midX)
        expectEqual(frame.midY, visible.midY)
        expectTrue(visible.contains(frame))
    }

    func testSmallScreenFitsSettings() {
        let visible = CGRect(x: 0, y: -768, width: 1024, height: 640)
        let frame = WindowPlacement.centered(size: CGSize(width: 500, height: 718), visibleFrame: visible)
        expectTrue(visible.contains(frame))
        expectEqual(frame.height, 624)
    }

    func testUnpluggedDisplayWindowReturnsOnScreen() {
        let visible = CGRect(x: 0, y: 40, width: 1440, height: 836)
        let offscreen = CGRect(x: 2400, y: 100, width: 500, height: 718)
        let frame = WindowPlacement.constrained(offscreen, to: visible)
        expectTrue(visible.contains(frame))
        expectEqual(frame.maxX, visible.maxX - 8)
        expectEqual(WindowPlacement.screenIndex(at: CGPoint(x: 2500, y: 1000), frames: [visible]), 0)
    }

    func testMissingExecutableOverrideDoesNotSilentlyUseAnotherAccount() {
        expectNil(CodexClient.locate(override: "/does/not/exist/codex"))
    }
}

private var failures: [String] = []
private func record(_ condition: Bool, _ detail: String, file: StaticString, line: UInt) {
    if !condition { failures.append("\(file):\(line): \(detail)") }
}
func expectEqual<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    record(a == b, "\(a) != \(b)", file: file, line: line)
}
func expectTrue(_ a: Bool, file: StaticString = #filePath, line: UInt = #line) {
    record(a, "Expected true", file: file, line: line)
}
func expectFalse(_ a: Bool, file: StaticString = #filePath, line: UInt = #line) {
    record(!a, "Expected false", file: file, line: line)
}
func expectNil<T>(_ a: T?, file: StaticString = #filePath, line: UInt = #line) {
    record(a == nil, "Expected nil", file: file, line: line)
}
func expectThrows<T>(_ expression: @autoclosure () throws -> T, _ detail: String = "",
                     file: StaticString = #filePath, line: UInt = #line) {
    do { _ = try expression(); record(false, "Expected error: \(detail)", file: file, line: line) }
    catch {}
}

@main
struct Checks {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let tests = QuotaTests()
        let checks: [(String, () throws -> Void)] = [
            ("weekly response and deduplication", tests.testActualWeeklyShapeAndMapDeduplication),
            ("legacy response and multiple windows", tests.testLegacyAndMultipleWindows),
            ("malformed responses", tests.testMalformedAndEmptyResponsesFailRatherThanZero),
            ("percentage boundaries", tests.testBoundaryPercentages),
            ("unknown windows and multiple buckets", tests.testUnknownDurationAndMultipleBuckets),
            ("countdown boundaries", tests.testCountdownBoundaries),
            ("display toggles and stale state", tests.testTitleTogglesAndStale),
            ("unavailable weekly window", tests.testUnavailableDoesNotInventWeekly),
            ("server restriction flag", tests.testRestrictionIsNotInferredFromPercentage),
            ("missing window keeps stale/restricted flags", tests.testUnavailableStillReportsStaleAndRestriction),
            ("bounded exponential backoff", tests.testRetryBackoffIsBounded),
            ("selection identity", tests.testExplicitSelectionSurvivesSlotChange),
            ("missing executable override", tests.testMissingExecutableOverrideDoesNotSilentlyUseAnotherAccount),
            ("keyboard/accessibility follows button screen", tests.testNonMouseActivationFollowsButton),
            ("mouse follows physical click screen", tests.testMouseActivationKeepsPhysicalScreen),
            ("display selection in global coordinates", tests.testDisplaySelectionUsesGlobalCoordinates),
            ("panel clamps to clicked display", tests.testPanelClampsToClickedDisplay),
            ("panel tracks another display", tests.testPanelTracksSwitchToAnotherDisplay),
            ("settings center on chosen screen", tests.testSettingsCenterOnChosenScreen),
            ("settings fit small screens", tests.testSmallScreenFitsSettings),
            ("unplugged display window recovery", tests.testUnpluggedDisplayWindowReturnsOnScreen),
            ("RPC handshake and fragmented notifications", tests.testRPCSuccess),
            ("RPC authentication failure", tests.testRPCAuth),
            ("RPC rate limiting", tests.testRPCRateLimit),
            ("RPC deadline and child cleanup", tests.testRPCTimeout),
            ("RPC early process exit", tests.testRPCExit)
        ]
        for (name, check) in checks {
            let before = failures.count
            do { try check() } catch { failures.append("\(name): \(error)") }
            print("\(failures.count == before ? "PASS" : "FAIL") \(name)")
        }
        for failure in failures { fputs(failure + "\n", stderr) }
        print("\(checks.count) checks; \(failures.count) failures")
        if !failures.isEmpty { exit(1) }
    }
}

extension QuotaTests {
    private func fakeServer(mode: String, run: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex")
        let source = """
        #!/usr/bin/python3
        import sys,json,time,os
        mode='\(mode)'
        if mode=='exit': sys.exit(1)
        if mode=='timeout': time.sleep(10); sys.exit(0)
        first=json.loads(sys.stdin.readline())
        assert first['method']=='initialize'
        assert first['params']['clientInfo']['name']=='quotabar'
        print(json.dumps({'id':1,'result':{'userAgent':'fixture'}}),flush=True)
        assert json.loads(sys.stdin.readline())['method']=='initialized'
        assert json.loads(sys.stdin.readline())['method']=='account/rateLimits/read'
        if mode=='auth':
            result={'id':2,'error':{'code':-32600,'message':'401 authentication required secret-do-not-show'}}
        elif mode=='rate':
            result={'id':2,'error':{'code':-32603,'message':'429 too many requests'}}
        else:
            print(json.dumps({'method':'notification','params':{}}),flush=True)
            result={'id':2,'result':{'rateLimits':{'primary':{'usedPercent':17,'windowDurationMins':10080,'resetsAt':1800000000}}}}
        line=json.dumps(result)+'\\n'
        sys.stdout.write(line[:12]); sys.stdout.flush()
        time.sleep(.02)
        sys.stdout.write(line[12:]); sys.stdout.flush()
        for line in sys.stdin: pass
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try run(script.path)
    }
    func testRPCSuccess() throws {
        try fakeServer(mode: "ok") { path in
            let result = try CodexClient.fetch(executable: path, timeout: 3)
            expectEqual(result.windows.first?.percent, "83%")
        }
    }
    func testRPCAuth() throws {
        try fakeServer(mode: "auth") { path in
            do { _ = try CodexClient.fetch(executable: path, timeout: 3); expectTrue(false) }
            catch {
                expectEqual((error as? QuotaError)?.localizedDescription, QuotaError.authentication.localizedDescription)
                expectFalse(error.localizedDescription.contains("secret-do-not-show"))
            }
        }
    }
    func testRPCRateLimit() throws {
        try fakeServer(mode: "rate") { path in
            do { _ = try CodexClient.fetch(executable: path, timeout: 3); expectTrue(false) }
            catch { expectEqual((error as? QuotaError)?.localizedDescription, QuotaError.rateLimited.localizedDescription) }
        }
    }
    func testRPCTimeout() throws {
        try fakeServer(mode: "timeout") { path in
            let start = ProcessInfo.processInfo.systemUptime
            do { _ = try CodexClient.fetch(executable: path, timeout: 0.2); expectTrue(false) }
            catch { expectEqual((error as? QuotaError)?.localizedDescription, QuotaError.timeout.localizedDescription) }
            expectTrue(ProcessInfo.processInfo.systemUptime - start < 2)
        }
    }
    func testRPCExit() throws {
        try fakeServer(mode: "exit") { path in
            expectThrows(try CodexClient.fetch(executable: path, timeout: 3))
        }
    }
}
