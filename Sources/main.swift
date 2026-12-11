// RC Keeper: a menu bar app that turns Remote Control back on for the pinned
// Claude Code sessions after the Claude desktop app restarts.
//
// Unofficial. Not made by, or affiliated with, Anthropic.
//
// How it works, and why it does nothing while Claude just runs:
//   * It holds one exit watch on the running Claude process. While Claude is
//     not running it listens for app launches instead. No timer repeats, and
//     nothing polls.
//   * When Claude launches it waits until Claude is ready, then for each pinned
//     session: opens it through its claude:// link, finds the "Remote Control"
//     switch in Claude's window through the macOS Accessibility API, and
//     presses it only if it is off. That is the same click a person would
//     make, so no model is called and no usage is spent.
//   * All of that runs on a background queue and then stops. Sessions that did
//     not come back are tried again a few times, further and further apart.
//
// Needs the Accessibility permission (System Settings → Privacy & Security).
//
// Command line, mostly for testing:
//   --version          print the version and exit
//   --diagnose         print what the Accessibility API shows of Claude; presses nothing
//   --restore-now      start, then run one restore, as the menu's "Restore now"
//   --no-prompt        do not bring up the system's permission prompt at start
//   --register-login / --unregister-login   the "Open at login" item
// Test mode: with RCKEEPER_TEST_DIR=/some/folder in the environment the app
// watches a stand-in app instead of Claude, keeps every file inside that
// folder, makes no Accessibility call, opens no claude:// link and saves no
// preference. See tests/.

import AppKit
import ApplicationServices
import Network
import ServiceManagement

let arguments = CommandLine.arguments
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
if arguments.contains("--version") {
    print("\(appName) \(appVersion)")
    exit(0)
}

let environment = ProcessInfo.processInfo.environment
let testFolder: URL? = environment["RCKEEPER_TEST_DIR"].flatMap {
    $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil
}
let testMode = testFolder != nil
let testTrusted = environment["RCKEEPER_TEST_TRUSTED"] == "1"
/// The app whose restarts are watched: Claude, or the stand-in in test mode.
let targetBundleID = testMode ? appBundleID + ".test-target" : claudeBundleID
let paths = testFolder.map { Paths.inside($0) } ?? Paths.real()
let prefs = Prefs(inMemory: testMode)

let recentLaunch: TimeInterval = 120      // "Claude just started" when RC Keeper itself starts
let recentBoot: TimeInterval = 900        // …or the Mac itself has only just started

func log(_ line: String) { appendLog(line, to: paths.log) }
func loadConfig() -> Config { Config.load(from: paths.config) }

/// Whether this app may use the Accessibility API. Test mode never asks the system.
func accessGranted() -> Bool { testMode ? testTrusted : AXIsProcessTrusted() }

/// A person is typing or clicking in Claude right now.
func userBusyInClaude() -> Bool {
    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundleID,
          let anyInput = CGEventType(rawValue: ~0) else { return false }
    return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 5
}

// MARK: - Accessibility
//
// Everything that talks to the Accessibility API goes through the few small
// functions below. In test mode each of them answers "nothing there" without
// making a call, so a test can neither read nor press anything in any app.

struct Node {
    let element: AXUIElement
    let role: String
    let subrole: String
    let label: String          // title, else description — lowercased
    let value: Bool?
    let children: [AXUIElement]
}

struct Window {
    let element: AXUIElement
    let title: String          // lowercased
}

let nodeAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute,
                      kAXDescriptionAttribute, kAXValueAttribute, kAXChildrenAttribute] as CFArray

func readNode(_ element: AXUIElement) -> Node? {
    guard !testMode else { return nil }
    var out: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, nodeAttributes, AXCopyMultipleAttributeOptions(rawValue: 0), &out) == .success,
          let values = out as? [AnyObject], values.count == 6 else { return nil }
    func text(_ i: Int) -> String { (values[i] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    let title = text(2)
    var children: [AXUIElement] = []
    if CFGetTypeID(values[5]) == CFArrayGetTypeID(), let kids = values[5] as? [AXUIElement] { children = kids }
    return Node(element: element, role: text(0), subrole: text(1),
                label: (title.isEmpty ? text(3) : title).lowercased(),
                value: (values[4] as? NSNumber)?.boolValue, children: children)
}

/// Claude's real windows. While the screen is locked macOS answers with the
/// application itself in place of its windows; that is not one.
func windows(of app: AXUIElement) -> [Window] {
    guard !testMode else { return [] }
    var value: AnyObject?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    var elements = (value as? [AXUIElement]) ?? []
    // Claude sometimes answers AXWindows with an empty list (seen right after
    // RC Keeper starts) while its focused or main window is there.
    if elements.isEmpty {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var one: AnyObject?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &one) == .success,
               let one = one, CFGetTypeID(one) == AXUIElementGetTypeID() {
                elements = [one as! AXUIElement]
                break
            }
        }
    }
    return elements.compactMap { element in
        var role: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        guard (role as? String) == (kAXWindowRole as String) else { return nil }
        var title: AnyObject?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
        return Window(element: element, title: (title as? String ?? "").lowercased())
    }
}

/// The screen is locked, or another user has the console. The Accessibility
/// API cannot see or press anything in Claude then.
func screenIsLocked() -> Bool {
    // Test mode: locked while a file named "locked" lies in the test folder.
    if let folder = testFolder { return FileManager.default.fileExists(atPath: folder.appendingPathComponent("locked").path) }
    if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
        if session["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        if let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool, !onConsole { return true }
    }
    return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
}

/// One Claude process as the Accessibility API addresses it.
func accessibilityHandle(_ pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    if !testMode { AXUIElementSetMessagingTimeout(app, 3) }     // a hung Claude never hangs this app
    return app
}

/// Depth-first under `root`, keeping the nodes `keep` accepts.
func search(_ root: AXUIElement, limit: Int = 40_000, keep: (Node) -> Bool) -> [Node] {
    var stack = [root]
    var hits: [Node] = []
    var visited = Set<AXUIElement>()
    var seen = 0
    while let element = stack.popLast(), seen < limit {
        guard visited.insert(element).inserted else { continue }    // a tree with a loop in it
        seen += 1
        guard let node = readNode(element) else { continue }
        if keep(node) { hits.append(node) }
        if node.role == "AXStaticText" || node.role == "AXImage" { continue }
        stack.append(contentsOf: node.children)
    }
    return hits
}

func isSwitch(_ n: Node, _ config: Config) -> Bool {
    looksLikeSwitch(role: n.role, subrole: n.subrole, label: n.label, config)
}

/// A session started from the phone has no switch: its panel shows
/// "Remote Control" as plain text, because it is always on.
func showsFixedRemoteLabel(_ root: AXUIElement, _ config: Config) -> Bool {
    !search(root) { node in
        guard !testMode, node.role == "AXStaticText" else { return false }
        var v: AnyObject?
        AXUIElementCopyAttributeValue(node.element, kAXValueAttribute as CFString, &v)
        let text = ((v as? String) ?? node.label).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return config.switchLabels.contains(text)
    }.isEmpty
}

func press(_ element: AXUIElement) -> Bool {
    !testMode && AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
}

func currentValue(_ element: AXUIElement) -> Bool? {
    guard !testMode else { return nil }
    var v: AnyObject?
    guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &v) == .success else { return nil }
    return (v as? NSNumber)?.boolValue
}

/// False only when the element says it is disabled.
func isEnabled(_ element: AXUIElement) -> Bool {
    guard !testMode else { return true }
    var v: AnyObject?
    guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &v) == .success else { return true }
    return (v as? NSNumber)?.boolValue ?? true
}

/// Chromium builds its accessibility tree only on request. Returns the
/// setting as it was.
@discardableResult
func setTree(_ app: AXUIElement, on: Bool) -> Bool {
    guard !testMode else { return false }
    var before: AnyObject?
    AXUIElementCopyAttributeValue(app, "AXManualAccessibility" as CFString, &before)
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    return (before as? NSNumber)?.boolValue == true
}

enum Located {
    /// The switch, and the control that had to be pressed to reveal it (to be pressed again afterwards).
    case found(Node, opener: AXUIElement?)
    /// Started from the phone: no switch, always on.
    case alwaysOn
    case missing(String)
}

/// The Remote Control switch of the session Claude now shows.
func locateSwitch(_ app: AXUIElement, title: String, config: Config) -> Located {
    let all = windows(of: app)
    guard !all.isEmpty else { return .missing(L("Claude 没有打开的窗口", "Claude has no open window")) }
    // A window named after the session is the one to use; otherwise any of them.
    let wanted = title.lowercased()
    let named = all.filter { !wanted.isEmpty && $0.title.contains(wanted) }
    let candidates = named.isEmpty ? all : named

    func visibleSwitches() -> [(window: Window, node: Node)] {
        var shown: [(window: Window, node: Node)] = []
        for window in candidates {
            let found = search(window.element) { isSwitch($0, config) }
            if found.count == 1 { shown.append((window, found[0])) }
        }
        return shown
    }
    var shown = visibleSwitches()
    if shown.isEmpty {
        // The page may still be drawing; look once more before touching anything.
        Thread.sleep(forTimeInterval: 1.5)
        shown = visibleSwitches()
    }
    if shown.count == 1 { return .found(shown[0].node, opener: nil) }
    if shown.count > 1 {
        // The link opens the session in the main window, not in a pop-out.
        let main = shown.filter { pair in
            search(pair.window.element) { config.popoutLabels.contains($0.label) }.isEmpty
        }
        if main.count == 1 { return .found(main[0].node, opener: nil) }
        return .missing(L("有 \(shown.count) 个窗口都显示着开关，不确定按哪个",
                          "\(shown.count) windows show the switch; not sure which one to press"))
    }

    if candidates.contains(where: { showsFixedRemoteLabel($0.element, config) }) { return .alwaysOn }

    // No switch anywhere: the panel that holds it may be hidden. Show it.
    // (Older Claude versions called it "session rail"; since a late-2026 update
    // it is the "Activity panel" toggle, AXCheckBox/AXToggleButton.) Chromium can
    // ignore a press or take a while to draw the panel, so wait for the switch
    // and look at the toggle's own state before pressing again.
    func waitForSwitch(in window: Window, _ seconds: TimeInterval) -> Node? {
        let until = Date().addingTimeInterval(seconds)
        repeat {
            Thread.sleep(forTimeInterval: 0.5)
            let found = search(window.element) { isSwitch($0, config) }
            if found.count == 1 { return found[0] }
        } while Date() < until
        return nil
    }
    for window in candidates {
        let toggles = search(window.element) {
            ($0.role == "AXButton" || $0.role == "AXCheckBox") && config.railLabels.contains($0.label)
        }
        guard let toggle = toggles.first else { continue }
        let before = currentValue(toggle.element)
        guard press(toggle.element) else { continue }
        if let found = waitForSwitch(in: window, 4) { return .found(found, opener: before == false ? toggle.element : nil) }
        // The press may not have taken: if the toggle still reads as before, try once more.
        if let was = before, currentValue(toggle.element) == was, press(toggle.element),
           let found = waitForSwitch(in: window, 4) {
            return .found(found, opener: was == false ? toggle.element : nil)
        }
        let alwaysOn = showsFixedRemoteLabel(window.element, config)
        // Put the panel back the way it was.
        if let was = before, let now = currentValue(toggle.element), now != was { _ = press(toggle.element) }
        Thread.sleep(forTimeInterval: 0.3)
        if alwaysOn { return .alwaysOn }
    }
    let titles = all.map { $0.title.isEmpty ? "(untitled)" : String($0.title.prefix(40)) }.joined(separator: " | ")
    log("no switch; windows: \(titles)")
    return .missing(L("界面上没有 Remote Control 开关（可能开在单独的窗口里，或被对话框挡住）",
                      "No Remote Control switch on screen (the session may be in its own window, or a dialog is in the way)"))
}

// MARK: - The app

typealias Job = (index: Int, session: PinnedSession)

final class Keeper: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let worker = DispatchQueue(label: "rckeeper.pass")
    let sessionReader = SessionReader(root: paths.sessions)
    var sessions: [PinnedSession] = []
    var headline = ""
    var isBusy = false
    var pending: Timer?
    var permissionTimer: Timer?
    var lastTrusted = false

    // What is being waited for. Exactly one of the first two is active.
    var claudeExit: DispatchSourceProcess?      // Claude runs: wait for that process to exit
    var watchedPID: pid_t = 0
    var watchedLaunch: Date?
    var watchingLaunches = false                // Claude does not run: wait for app launches
    /// Claude restarted behind a locked screen; the unlock is listened for only then.
    var owedAfterUnlock = false {
        didSet { if owedAfterUnlock != oldValue { watchUnlock(owedAfterUnlock) } }
    }

    /// Every pass belongs to one launch of Claude. When Claude quits the
    /// number moves on and a pass still running for the old launch stops.
    let stateLock = NSLock()
    var generation = 0
    var gone: (pid: pid_t, launched: Date?)?    // the Claude process just seen to exit
    var passWake: DispatchSemaphore?            // ends a pass's long wait early

    var trusted: Bool { accessGranted() }
    var isPaused: Bool { prefs.bool("paused") }
    var hadProblem: Bool { prefs.integer("lastDone") < prefs.integer("lastTotal") }

    func applicationDidFinishLaunching(_ note: Notification) {
        try? FileManager.default.createDirectory(at: paths.support, withIntermediateDirectories: true)
        if !testMode { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 3) }

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu

        // macOS announces changes to the Accessibility permission list; the
        // icon follows without anything having to poll for it.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(permissionMayHaveChanged),
                                                            name: NSNotification.Name("com.apple.accessibility.api"), object: nil)

        // Claude may already be up when both start at login: treat that as a
        // launch, once. A Claude that has been running for a while is left
        // alone, so a person at work in it never has the window moved.
        let justBooted = ProcessInfo.processInfo.systemUptime < recentBoot
        if let claude = runningClaude() {
            watch(claude)
            let launched = claude.launchDate?.timeIntervalSince1970 ?? 0
            let age = Date().timeIntervalSince1970 - launched
            if age < recentLaunch || justBooted, prefs.double("handledLaunch") != launched, !isPaused {
                schedulePass(after: max(2, loadConfig().launchDelay - age))
            }
        } else {
            watchLaunches(true)
            if justBooted, prefs.bool("openClaude") {
                log("opening Claude after login")
                reopenClaude()                  // its launch notification starts the pass
            }
        }
        lastTrusted = trusted
        refresh()
        log("started \(appVersion), accessibility \(lastTrusted ? "granted" : "NOT granted")\(testMode ? ", TEST MODE" : "")")
        // Same as the menu's "restore now"; used to test after an update.
        if arguments.contains("--restore-now"), trusted, runningClaude() != nil {
            later(2) { [weak self] in self?.startPass(manual: true, onlyFailed: false) }
        }

        // First run: bring up the system's own permission prompt, then look
        // for the grant for a while so the icon clears by itself.
        if !lastTrusted {
            if !arguments.contains("--no-prompt"), !testMode { askForAccess() }
            watchForPermission()
        }
    }

    /// Runs `work` once on the main thread after `seconds`. The system may move
    /// it a little to group it with other wake-ups.
    @discardableResult
    func later(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in work() }
        timer.tolerance = min(10, max(0.2, seconds * 0.1))
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    // MARK: noticing Claude quit and launch

    func runningClaude() -> NSRunningApplication? {
        // The list can still hold, for a moment, the process whose exit was just seen.
        stateLock.lock(); let gone = self.gone; stateLock.unlock()
        return NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).first {
            !$0.isTerminated && !($0.processIdentifier == gone?.pid && $0.launchDate == gone?.launched)
        }
    }

    func isClaude(_ app: NSRunningApplication) -> Bool {
        if app.bundleIdentifier == targetBundleID { return true }
        // During an update the bundle can be unreadable for a moment; the path still says what it is.
        return !testMode && app.executableURL?.path.hasSuffix("Claude.app/Contents/MacOS/Claude") == true
    }

    /// Waits for this Claude process to exit. Costs nothing until it does.
    func watch(_ claude: NSRunningApplication) {
        let pid = claude.processIdentifier
        guard pid > 0, pid != watchedPID else { return }
        claudeExit?.cancel()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in self?.claudeExited(pid) }
        claudeExit = source
        watchedPID = pid
        watchedLaunch = claude.launchDate
        source.resume()
        watchLaunches(false)
        log("claude is running (pid \(pid)); waiting for it to quit")
        // It may have gone in the instant before the watch was set.
        if kill(pid, 0) != 0, errno == ESRCH { claudeExited(pid) }
    }

    /// App launches are listened for only while no Claude is known to run.
    func watchLaunches(_ on: Bool) {
        guard on != watchingLaunches else { return }
        watchingLaunches = on
        let center = NSWorkspace.shared.notificationCenter
        if on {
            center.addObserver(self, selector: #selector(appLaunched(_:)),
                               name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        } else {
            center.removeObserver(self, name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        }
    }

    /// Nothing can be pressed behind a locked screen; what is owed is done
    /// the moment it unlocks.
    func watchUnlock(_ on: Bool) {
        let unlocked = NSNotification.Name("com.apple.screenIsUnlocked")
        let center = NSWorkspace.shared.notificationCenter
        if on {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenUnlocked), name: unlocked, object: nil)
            center.addObserver(self, selector: #selector(screenUnlocked),
                               name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        } else {
            DistributedNotificationCenter.default().removeObserver(self, name: unlocked, object: nil)
            center.removeObserver(self, name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        }
    }

    /// Asks Claude to show its window again (or starts it), without bringing it forward.
    func reopenClaude() {
        if testMode { log("test mode: app not opened"); return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: targetBundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
    }

    @objc func appLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        guard isClaude(app) else {
            // Awake anyway: a Claude whose own launch was never announced is noticed here.
            catchMissedLaunch()
            return
        }
        watch(app)
        if isPaused { log("claude launched; paused, nothing done"); refresh(); return }
        schedulePass(after: loadConfig().launchDelay)
    }

    func claudeExited(_ pid: pid_t) {
        guard pid == watchedPID else { return }
        claudeExit?.cancel()
        claudeExit = nil
        watchedPID = 0
        stateLock.lock(); gone = (pid, watchedLaunch); stateLock.unlock()
        // An update quits and starts Claude twice within seconds; only the
        // last copy standing counts.
        if let other = runningClaude() {
            log("a claude process quit; another is running")
            watch(other)
            let launched = other.launchDate?.timeIntervalSince1970 ?? 0
            if !isPaused, launched > 0, prefs.double("handledLaunch") != launched {
                schedulePass(after: max(2, loadConfig().launchDelay - (Date().timeIntervalSince1970 - launched)))
            }
            return
        }
        watchLaunches(true)
        pending?.invalidate()
        pending = nil
        owedAfterUnlock = false
        nextGeneration()
        // Their Remote Control went down with Claude.
        for i in sessions.indices { sessions[i].outcome = .unknown }
        headline = ""
        refresh()
        log("claude quit")
        // An update swaps the whole app bundle while the new copy starts, and
        // macOS may then never announce that launch (seen with a real update).
        // So look a few times after every quit; each look is a one-off.
        for delay in [5.0, 15, 30, 60, 120, 300] {
            later(delay) { [weak self] in self?.catchMissedLaunch() }
        }
    }

    /// Starts the launch pass for a Claude that came up without a launch notice.
    func catchMissedLaunch() {
        guard watchedPID == 0, let claude = runningClaude() else { return }
        watch(claude)
        guard pending == nil, !isBusy, !isPaused else { return }
        let launched = claude.launchDate?.timeIntervalSince1970 ?? 0
        guard launched > 0, prefs.double("handledLaunch") != launched else { return }
        log("claude is running again but its launch was not announced; restoring anyway")
        let age = Date().timeIntervalSince1970 - launched
        schedulePass(after: max(2, loadConfig().launchDelay - age))
    }

    @objc func screenUnlocked() {
        guard owedAfterUnlock, !isPaused, !isBusy, pending == nil, runningClaude() != nil else { return }
        log("screen unlocked; doing what is owed")
        schedulePass(after: 4, reason: L("刚解锁", "Just unlocked"))
    }

    func schedulePass(after delay: TimeInterval, reason: String = L("Claude 刚启动", "Claude just started")) {
        pending?.invalidate()
        headline = L("\(reason)，\(Int(delay)) 秒后开始恢复", "\(reason); restoring in \(Int(delay)) s")
        pending = later(delay) { [weak self] in
            self?.pending = nil
            self?.startPass(manual: false, onlyFailed: false)
        }
        refresh()
        log("pass scheduled in \(Int(delay))s")
    }

    @discardableResult
    func nextGeneration() -> Int {
        stateLock.lock()
        generation += 1
        let number = generation
        let wake = passWake
        stateLock.unlock()
        wake?.signal()
        return number
    }

    func isCurrent(_ number: Int) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return number == generation
    }

    // MARK: one restore pass

    func startPass(manual: Bool, onlyFailed: Bool, attempt: Int = 0) {
        if isBusy {
            // A pass for a Claude that just quit is still winding down.
            guard !manual, attempt < 20 else { return }
            later(2) { [weak self] in
                self?.startPass(manual: manual, onlyFailed: onlyFailed, attempt: attempt + 1)
            }
            return
        }
        guard let claude = runningClaude() else { headline = ""; refresh(); return }
        let config = loadConfig()
        guard trusted else {
            log("pass skipped: accessibility not granted")
            headline = ""
            refresh()
            if !manual {
                alert(L("RC Keeper：没有「辅助功能」权限，Claude 重启后没能恢复 Remote Control。请在 Mac 上重新授权。",
                        "RC Keeper: no Accessibility permission, so Remote Control was not restored after Claude restarted. Grant it again on the Mac."), config)
            }
            return
        }
        let read = sessionReader.read()
        if screenIsLocked() {
            // The usual case when nobody is at the Mac. Say so, and wait.
            log("screen is locked: \(read.pinned.count) pinned session(s) wait for the unlock")
            let firstNotice = !owedAfterUnlock
            owedAfterUnlock = true
            sessions = read.pinned
            for i in sessions.indices {
                sessions[i].outcome = .failed(L("Mac 锁着屏，解锁后会自动恢复", "The Mac is locked; will restore after unlock"))
            }
            headline = ""
            record(done: 0, total: sessions.count)
            refresh()
            if firstNotice, !sessions.isEmpty {
                alert(L("RC Keeper：Claude 重启了，但 Mac 锁着屏，\(sessions.count) 个置顶 session 的 Remote Control 还没恢复。解锁 Mac 后会自动恢复。",
                        "RC Keeper: Claude restarted while the Mac was locked. Remote Control is still off for \(sessions.count) pinned session(s); it will be restored when the Mac is unlocked."), config)
            }
            return
        }
        owedAfterUnlock = false
        prefs.set(claude.launchDate?.timeIntervalSince1970 ?? 0, "handledLaunch")
        if onlyFailed {
            for i in sessions.indices where sessions[i].failure != nil { sessions[i].outcome = .waiting }
        } else {
            sessions = read.pinned
            for i in sessions.indices { sessions[i].outcome = .waiting }
        }
        let work: [Job] = sessions.enumerated().compactMap { index, session in
            if case .waiting = session.outcome { return (index, session) }
            return nil
        }
        guard !work.isEmpty else {
            headline = ""
            if !onlyFailed { record(done: 0, total: 0) }
            refresh()
            return
        }
        isBusy = true
        headline = L("正在恢复…", "Restoring…")
        refresh()
        log("pass started (\(manual ? "manual" : "auto")\(onlyFailed ? ", failed only" : "")): \(work.count) session(s)")

        let number = nextGeneration()
        let wake = DispatchSemaphore(value: 0)
        stateLock.lock(); passWake = wake; stateLock.unlock()
        let returnTo = read.lastFocused
        let pid = claude.processIdentifier
        worker.async { [weak self] in
            self?.runPass(work, generation: number, auto: !manual, returnTo: returnTo, pid: pid, config: config, wake: wake)
        }
    }

    /// Runs on the worker queue; every UI change hops back to the main queue.
    func runPass(_ work: [Job], generation number: Int, auto: Bool, returnTo: String?, pid: pid_t, config: Config,
                 wake: DispatchSemaphore) {
        let alive: () -> Bool = { [weak self] in
            (self?.isCurrent(number) ?? false) && NSRunningApplication(processIdentifier: pid)?.isTerminated == false
        }
        /// The long wait between retry rounds. Sleeps without waking up; ends
        /// early when Claude quits or the person pauses.
        func pause(_ seconds: TimeInterval) {
            let until = DispatchTime.now() + seconds
            while alive(), !prefs.bool("paused"), DispatchTime.now() < until {
                _ = wake.wait(timeout: until)
            }
        }
        func say(_ text: String) {
            DispatchQueue.main.async { if self.isBusy { self.headline = text; self.refresh() } }
        }
        /// False when a person is still at work in Claude after `limit`.
        func waitForQuietUser(_ limit: TimeInterval) -> Bool {
            let until = Date().addingTimeInterval(limit)
            while userBusyInClaude(), Date() < until, alive() { Thread.sleep(forTimeInterval: 1) }
            return !userBusyInClaude()
        }

        let app = accessibilityHandle(pid)

        if auto {
            // After a reboot the network can come up after Claude does.
            say(L("等网络连上…", "Waiting for the network…"))
            if !waitForNetwork(config.networkWait, alive) { log("no network after \(Int(config.networkWait))s; trying anyway") }
        }
        let treeWasOn = setTree(app, on: true)
        say(L("等 Claude 准备好…", "Waiting for Claude to be ready…"))
        if !waitUntilReady(app, limit: config.readyWait, alive) { log("claude's window not ready after \(Int(config.readyWait))s; trying anyway") }
        if auto, !waitForQuietUser(config.quietWait) { log("someone is working in Claude; going ahead after \(Int(config.quietWait))s") }

        var lockedOut = false
        func attempt(_ items: [Job]) -> [Job] {
            var failed: [Job] = []
            for (position, entry) in items.enumerated() {
                guard alive() else { break }
                if screenIsLocked() {
                    lockedOut = true
                    for rest in items[position...] {
                        failed.append(rest)
                        set(rest.index, .failed(L("Mac 锁屏了，解锁后会自动恢复", "The Mac got locked; will restore after unlock")))
                    }
                    log("screen locked during the pass: \(items.count - position) session(s) wait for the unlock")
                    return failed
                }
                if auto { _ = waitForQuietUser(10) }      // let a sentence be finished
                set(entry.index, .working)
                let outcome = restore(entry.session, isShown: entry.session.sessionID == returnTo, app: app, config: config, alive: alive)
                switch outcome {
                case .failed(let why):
                    failed.append(entry)
                    log("failed: \(entry.session.title) — \(why)")
                case .skipped(let why): log("skipped: \(entry.session.title) — \(why)")
                default: log("ok: \(entry.session.title)")
                }
                set(entry.index, outcome)
            }
            // Put the window back where it was.
            if let back = returnTo, back != items.last?.session.sessionID, alive() { open(back, activate: false) }
            return failed
        }

        var failed = attempt(work)
        if auto {
            // What failed may only need time: a window still being restored, a
            // dialog in the way, a network that is not up yet.
            for (round, delay) in config.retryDelays.enumerated() {
                guard !failed.isEmpty, !lockedOut, alive(), !prefs.bool("paused") else { break }
                say(L("\(failed.count) 个没成功，\(friendly(seconds: delay))后重试（第 \(round + 1)/\(config.retryDelays.count) 次）",
                      "\(failed.count) not restored; retrying in \(friendly(seconds: delay)) (round \(round + 1) of \(config.retryDelays.count))"))
                if delay > 30, !treeWasOn { setTree(app, on: false) }     // no cost to Claude while waiting
                pause(delay)
                guard alive(), !prefs.bool("paused") else { break }
                if screenIsLocked() { lockedOut = true; break }
                guard waitForQuietUser(300) else { log("retry round \(round + 1) skipped: someone is working in Claude"); continue }
                setTree(app, on: true)
                Thread.sleep(forTimeInterval: 1.5)
                say(L("正在重试…", "Retrying…"))
                log("retry round \(round + 1): \(failed.count) session(s)")
                failed = attempt(failed)
            }
        }
        if !treeWasOn { setTree(app, on: false) }

        let stillAlive = alive()
        DispatchQueue.main.async {
            self.isBusy = false
            self.headline = ""
            self.stateLock.lock()
            if self.passWake === wake { self.passWake = nil }
            self.stateLock.unlock()
            let settled = self.sessions.filter { $0.isSettled }.count
            if stillAlive {
                if lockedOut { self.owedAfterUnlock = true }
                self.record(done: settled, total: self.sessions.count)
                let missing = self.sessions.compactMap { s in s.failure.map { L("\(s.title)（\($0)）", "\(s.title) (\($0))") } }
                if auto, !missing.isEmpty {
                    self.alert(L("RC Keeper：Claude 重启后有 \(missing.count) 个置顶 session 没能恢复 Remote Control：\(missing.joined(separator: "；"))",
                                 "RC Keeper: after Claude restarted, Remote Control could not be restored for \(missing.count) pinned session(s): \(missing.joined(separator: "; "))"), config)
                }
            }
            self.refresh()
            log("pass ended: \(settled)/\(self.sessions.count) settled\(stillAlive ? "" : " (stopped: Claude quit)")")
        }
    }

    func waitForNetwork(_ limit: TimeInterval, _ alive: () -> Bool) -> Bool {
        let monitor = NWPathMonitor()
        let up = DispatchSemaphore(value: 0)
        monitor.pathUpdateHandler = { if $0.status == .satisfied { up.signal() } }
        monitor.start(queue: DispatchQueue(label: "rckeeper.network"))
        defer { monitor.cancel() }
        let until = Date().addingTimeInterval(limit)
        while Date() < until, alive() {
            if up.wait(timeout: .now() + 1) == .success { return true }
        }
        return false
    }

    /// Claude has a window with its controls drawn. If it has no window at
    /// all, it is asked to show one.
    func waitUntilReady(_ app: AXUIElement, limit: TimeInterval, _ alive: () -> Bool) -> Bool {
        let started = Date()
        var askedForWindow = false
        while Date().timeIntervalSince(started) < limit, alive() {
            let open = windows(of: app)
            if open.contains(where: { search($0.element, limit: 800) { $0.role == "AXButton" }.count >= 8 }) { return true }
            if open.isEmpty, !askedForWindow, Date().timeIntervalSince(started) > 6 {
                askedForWindow = true
                log("claude has no window; asking it to show one")
                DispatchQueue.main.async { self.reopenClaude() }
            }
            Thread.sleep(forTimeInterval: 1)
        }
        return false
    }

    func restore(_ session: PinnedSession, isShown: Bool, app: AXUIElement, config: Config, alive: () -> Bool) -> Outcome {
        let openedAt = Date()
        open(session.sessionID, activate: false)
        Thread.sleep(forTimeInterval: config.settle)
        // Never press a switch that may belong to another session. The session
        // Claude already shows writes no new line, so it is given less time.
        var shown = claudeShowed(session, since: openedAt, log: paths.claudeLog)
        let limit = config.settle + (isShown ? 2 : config.focusWait)
        while !shown, Date().timeIntervalSince(openedAt) < limit, alive() {
            Thread.sleep(forTimeInterval: 0.5)
            shown = claudeShowed(session, since: openedAt, log: paths.claudeLog)
        }
        guard alive() else { return .failed(L("Claude 退出了", "Claude quit")) }
        guard shown || isShown else {
            return .failed(L("Claude 没有切到这个 session（可能还没加载完，或被对话框挡住）",
                             "Claude did not switch to this session (still loading, or a dialog is in the way)"))
        }

        let target: Node
        let opener: AXUIElement?
        switch locateSwitch(app, title: session.title, config: config) {
        case .alwaysOn:
            return .skipped(L("从手机开的 session，Remote Control 一直开着，不用处理",
                              "Started from the phone: Remote Control is always on, nothing to do"))
        case .missing(let why): return .failed(why)
        case .found(let node, let revealedBy): target = node; opener = revealedBy
        }
        defer { if let opener = opener { _ = press(opener) } }

        // The state can lag behind the element for a moment; never press blind.
        var state = target.value
        var reads = 0
        while state == nil, reads < 4 {
            Thread.sleep(forTimeInterval: 0.7)
            state = currentValue(target.element)
            reads += 1
        }
        guard let isOn = state else { return .failed(L("读不到开关是开还是关，没有按", "Could not read whether the switch is on or off; not pressed")) }
        if isOn { return .alreadyOn }
        // A session started from a phone has its switch locked.
        guard isEnabled(target.element) else { return .skipped(L("开关是锁定的，不用处理", "The switch is locked; nothing to do")) }
        guard press(target.element) else { return .failed(L("开关按不动", "The switch could not be pressed")) }

        let pressedAt = Date()
        while Date().timeIntervalSince(pressedAt) < config.verifyWait, alive() {
            Thread.sleep(forTimeInterval: 0.5)
            guard currentValue(target.element) == true else { continue }
            // Claude's log names the session it connected: make sure it is this one.
            if connectedAnotherSession(claudeLogLines(since: pressedAt, in: paths.claudeLog), wanted: session.sessionID) {
                return .failed(L("开关开在了别的 session 上，这个没有恢复", "The switch turned on for another session; this one was not restored"))
            }
            return .on
        }
        return .failed(L("按了开关，但没有变成开启（可能是网络）", "Pressed the switch, but it did not turn on (maybe the network)"))
    }

    func set(_ index: Int, _ outcome: Outcome) {
        DispatchQueue.main.async {
            guard index < self.sessions.count else { return }
            self.sessions[index].outcome = outcome
            if self.isBusy, case .working = outcome {
                self.headline = L("正在恢复…", "Restoring…") + " \(self.sessions.filter { $0.isSettled }.count)/\(self.sessions.count)"
                self.refresh()
            }
        }
    }

    func record(done: Int, total: Int) {
        prefs.set(Date().timeIntervalSince1970, "lastAt")
        prefs.set(done, "lastDone")
        prefs.set(total, "lastTotal")
    }

    /// Opens a session in Claude. Never when Claude is not running: the link
    /// would start it again in the middle of its own restart.
    func open(_ sessionID: String, activate: Bool) {
        guard runningClaude() != nil, let url = sessionLink(sessionID) else { return }
        if testMode { log("test mode: link not opened for \(sessionID)"); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        config.addsToRecentItems = false
        NSWorkspace.shared.open(url, configuration: config, completionHandler: nil)
    }

    /// Tells the person, away from the Mac, that sessions stayed off: runs the
    /// command from config.json with the message as its last argument.
    func alert(_ message: String, _ config: Config) {
        guard let program = config.onFailureCommand.first else { return }
        if let problem = runFailureCommand(config.onFailureCommand, message: message) {
            log("alert could not be sent: \(problem)")
        } else {
            log("alert sent through \(program)")
        }
    }

    /// Writes what the Accessibility API sees of Claude's windows and controls,
    /// to adjust the labels in config.json after a Claude update. Presses nothing.
    @objc func exportDiagnostics() {
        guard trusted, let claude = runningClaude() else { return }
        let pid = claude.processIdentifier
        worker.async {
            let app = accessibilityHandle(pid)
            let treeWasOn = setTree(app, on: true)
            Thread.sleep(forTimeInterval: 3)
            let roles: Set<String> = ["AXCheckBox", "AXSwitch", "AXButton", "AXPopUpButton", "AXMenuButton", "AXRadioButton"]
            var lines = ["\(stamp())"]
            var total = 0
            for window in windows(of: app) {
                let nodes = search(window.element) { roles.contains($0.role) && !$0.label.isEmpty }
                total += nodes.count
                lines.append("== window [\(window.title)] — \(nodes.count) controls")
                for n in nodes.prefix(1500) {
                    lines.append("\(n.role)\t\(n.subrole)\tvalue=\(n.value.map { $0 ? "1" : "0" } ?? "-")\t\(n.label.prefix(80))")
                }
            }
            try? lines.joined(separator: "\n").write(to: paths.dump, atomically: true, encoding: .utf8)
            if !treeWasOn { setTree(app, on: false) }
            log("diagnostics written: \(total) controls")
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting([paths.dump]) }
        }
    }

    // MARK: the Accessibility permission

    /// After the prompt a person needs a minute or so in System Settings. The
    /// system's own notice normally reports the grant; this looks a few times
    /// as well, for ten minutes, and then stops.
    func watchForPermission() {
        permissionTimer?.invalidate()
        var checks = 0
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] timer in
            checks += 1
            guard let self = self else { timer.invalidate(); return }
            self.permissionChecked()
            if self.lastTrusted || checks >= 120 {
                timer.invalidate()
                self.permissionTimer = nil
            }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    @objc func permissionMayHaveChanged() {
        // The answer follows the notice by a moment.
        later(1.5) { [weak self] in self?.permissionChecked() }
    }

    func permissionChecked() {
        let now = trusted
        guard now != lastTrusted else { return }
        lastTrusted = now
        log(now ? "accessibility granted" : "accessibility permission is gone")
        if now { permissionTimer?.invalidate(); permissionTimer = nil }
        refresh()
    }

    // MARK: menu bar

    /// One line saying what RC Keeper is doing or waiting for.
    var statusLine: String {
        if !trusted { return L("还不能工作：需要「辅助功能」权限", "Cannot work yet: needs the Accessibility permission") }
        if !headline.isEmpty { return headline }
        if owedAfterUnlock { return L("Mac 锁屏期间 Claude 重启过：解锁后自动恢复", "Claude restarted while the Mac was locked: restores after unlock") }
        if isPaused { return L("已暂停，Claude 重启后不会自动恢复", "Paused: nothing is restored when Claude restarts") }
        if runningClaude() == nil { return L("待命：Claude 没有运行", "Standing by: Claude is not running") }
        return L("待命：Claude 下次重启后会自动恢复", "Standing by: restores after Claude's next restart")
    }

    var lastLine: String {
        lastResultLine(at: prefs.double("lastAt"), done: prefs.integer("lastDone"), total: prefs.integer("lastTotal"))
    }

    func refresh() {
        let busy = isBusy || pending != nil
        let name = !trusted ? "antenna.radiowaves.left.and.right.slash"
                 : busy ? "arrow.triangle.2.circlepath"
                 : (hadProblem || isPaused) ? "antenna.radiowaves.left.and.right.slash"
                 : "antenna.radiowaves.left.and.right"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: appName)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "\(appName) — \(statusLine)\n\(lastLine)"
    }

    func symbol(_ name: String, _ color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ title: String, in target: NSMenu? = nil) {
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            entry.isEnabled = false
            (target ?? menu).addItem(entry)
        }
        @discardableResult
        func action(_ title: String, _ selector: Selector, in target: NSMenu? = nil) -> NSMenuItem {
            let entry = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            entry.target = self
            (target ?? menu).addItem(entry)
            return entry
        }
        permissionChecked()
        info(statusLine)
        info(lastLine)
        if !trusted {
            menu.addItem(.separator())
            action(L("授予「辅助功能」权限…", "Grant the Accessibility permission…"), #selector(askForAccess))
        }

        // The pinned sessions, as they stand; read fresh while nothing runs.
        if !isBusy {
            let fresh = sessionReader.read().pinned
            let known = Dictionary(sessions.map { ($0.sessionID, $0.outcome) }, uniquingKeysWith: { a, _ in a })
            sessions = fresh.map { s in var s = s; s.outcome = known[s.sessionID] ?? .unknown; return s }
        }
        menu.addItem(.separator())
        if sessions.isEmpty {
            info(L("没有置顶的 session（在 Claude 里置顶后就会被照看）", "No pinned sessions (pin one in Claude and it is looked after)"))
        } else {
            info(L("置顶的 session（点一下在 Claude 里打开）", "Pinned sessions (click to open in Claude)"))
            for s in sessions.reversed() {
                let row = action(s.title, #selector(openSession(_:)))
                row.representedObject = s.sessionID
                var detail = ""
                switch s.outcome {
                case .on: row.image = symbol("checkmark.circle.fill", .systemGreen); detail = L("已开启", "Turned on")
                case .alreadyOn: row.image = symbol("checkmark.circle.fill", .systemGreen); detail = L("本来就开着", "Was already on")
                case .skipped(let why): row.image = symbol("minus.circle", .secondaryLabelColor); detail = why
                case .waiting: row.image = symbol("clock", .secondaryLabelColor); detail = L("排队中", "Waiting")
                case .working: row.image = symbol("arrow.triangle.2.circlepath", .systemBlue); detail = L("处理中", "Working")
                case .failed(let why): row.image = symbol("exclamationmark.triangle.fill", .systemOrange); detail = why
                case .unknown: row.image = symbol("circle.dotted", .secondaryLabelColor)
                }
                if !detail.isEmpty {
                    if #available(macOS 14.4, *) { row.subtitle = detail } else { row.title = "\(s.title) — \(detail)" }
                }
            }
        }

        menu.addItem(.separator())
        let failedCount = sessions.filter { $0.failure != nil }.count
        let canRun = trusted && !isBusy && runningClaude() != nil
        if failedCount > 0 {
            action(L("只重试没成功的 \(failedCount) 个", "Retry the \(failedCount) that failed"), #selector(retryFailed)).isEnabled = canRun
        }
        let now = action(isBusy ? L("正在恢复…", "Restoring…") : L("现在恢复一次", "Restore now"), #selector(restoreNow))
        now.isEnabled = canRun
        now.toolTip = L("会让 Claude 窗口依次切过每个置顶的 session，每个约 3 秒",
                        "Claude's window steps through each pinned session, about 3 s each")
        action(L("暂停自动恢复", "Pause automatic restore"), #selector(togglePause)).state = isPaused ? .on : .off
        action(L("登录时自动启动", "Open at login"), #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off

        let more = NSMenu()
        more.autoenablesItems = false
        let openClaude = action(L("Mac 重启登录后，顺便打开 Claude", "After the Mac restarts and you log in, open Claude too"),
                                #selector(toggleOpenClaude), in: more)
        openClaude.state = prefs.bool("openClaude") ? .on : .off
        info(loadConfig().onFailureCommand.isEmpty ? L("恢复失败时：不通知", "When a restore fails: no notice")
                                                   : L("恢复失败时：会运行你设置的命令", "When a restore fails: runs your command"), in: more)
        more.addItem(.separator())
        action(L("打开日志", "Open the log"), #selector(openLog), in: more)
        action(L("在访达中显示设置文件夹", "Show the settings folder in Finder"), #selector(revealSupport), in: more)
        action(L("导出诊断信息（只读，不点任何东西）", "Export diagnostics (read-only, presses nothing)"),
               #selector(exportDiagnostics), in: more).isEnabled = canRun
        action(L("项目主页（GitHub）", "Project page (GitHub)"), #selector(openProjectPage), in: more)
        more.addItem(.separator())
        info("\(appName) \(appVersion)", in: more)
        let moreItem = NSMenuItem(title: L("更多", "More"), action: nil, keyEquivalent: "")
        moreItem.submenu = more
        menu.addItem(moreItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("退出 RC Keeper", "Quit RC Keeper"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        refresh()
    }

    @objc func openSession(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        open(id, activate: true)
    }

    @objc func askForAccess() {
        guard !testMode else { return }
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        if !trusted { watchForPermission() }
    }

    @objc func restoreNow() {
        pending?.invalidate()
        pending = nil
        startPass(manual: true, onlyFailed: false)
    }

    @objc func retryFailed() {
        startPass(manual: true, onlyFailed: true)
    }

    @objc func togglePause() {
        prefs.set(!isPaused, "paused")
        if isPaused {
            pending?.invalidate()
            pending = nil
            if !isBusy { headline = "" }
            stateLock.lock(); let wake = passWake; stateLock.unlock()
            wake?.signal()                      // a pass waiting for its next retry round stops now
        }
        log(isPaused ? "paused" : "resumed")
        refresh()
    }

    @objc func toggleOpenClaude() {
        prefs.set(!prefs.bool("openClaude"), "openClaude")
    }

    @objc func openLog() {
        NSWorkspace.shared.open(paths.log)
    }

    @objc func revealSupport() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.log])
    }

    @objc func openProjectPage() {
        if let url = URL(string: projectPage) { NSWorkspace.shared.open(url) }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            log("login item: \(error.localizedDescription)")
        }
    }
}

// MARK: - Start

if arguments.contains("--unregister-login") {
    try? SMAppService.mainApp.unregister()
    exit(0)
}
// Read-only look at what the Accessibility API shows of Claude, printed to
// the terminal: which windows there are and where the switch is. Presses nothing.
if arguments.contains("--diagnose") {
    print("accessibility permission:", accessGranted() ? "granted" : "NOT granted")
    print("screen locked:", screenIsLocked(), "| frontmost app:", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")
    guard let claude = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).first else {
        print("Claude is not running")
        exit(1)
    }
    let target = accessibilityHandle(claude.processIdentifier)
    let treeWasOn = setTree(target, on: true)
    Thread.sleep(forTimeInterval: 3)
    let config = loadConfig()
    let found = windows(of: target)
    print("windows:", found.count, "| tree was already on:", treeWasOn)
    for window in found {
        let nodes = search(window.element) { _ in true }
        func describe(_ n: Node) -> String {
            "\(n.role)/\(n.subrole.isEmpty ? "-" : n.subrole) '\(n.label)' value=\(n.value.map { $0 ? "1" : "0" } ?? "-") enabled=\(isEnabled(n.element))"
        }
        print("== window [\(window.title)] nodes=\(nodes.count) buttons=\(nodes.filter { $0.role == "AXButton" }.count)")
        print("   switch:", nodes.filter { isSwitch($0, config) }.map(describe))
        print("   rail toggle:", nodes.filter { ($0.role == "AXButton" || $0.role == "AXCheckBox") && config.railLabels.contains($0.label) }.map(describe))
        print("   pop-out marker:", nodes.filter { config.popoutLabels.contains($0.label) }.map(describe))
        print("   other toggles:", nodes.filter { $0.role == "AXCheckBox" && !isSwitch($0, config) }.map { "'\($0.label)'=\($0.value.map { $0 ? "1" : "0" } ?? "-")" })
    }
    if !treeWasOn { setTree(target, on: false) }
    exit(0)
}
// Two copies would press the same switches at the same time. That includes a
// copy built from another checkout under a different bundle identifier.
if !testMode {
    let me = ProcessInfo.processInfo.processIdentifier
    let twin = NSWorkspace.shared.runningApplications.contains { other in
        other.processIdentifier != me && !other.isTerminated
            && (other.bundleIdentifier == appBundleID || other.executableURL?.lastPathComponent == executableName)
    }
    if twin {
        FileHandle.standardError.write(Data("\(appName) is already running; this copy quits.\n".utf8))
        exit(0)
    }
}
let app = NSApplication.shared
let keeper = Keeper()
app.delegate = keeper
app.setActivationPolicy(.accessory)
if arguments.contains("--register-login"), !testMode, SMAppService.mainApp.status != .enabled {
    do { try SMAppService.mainApp.register() } catch { log("login item: \(error.localizedDescription)") }
}
app.run()
