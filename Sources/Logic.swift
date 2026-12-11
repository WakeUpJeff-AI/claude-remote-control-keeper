// RC Keeper: the parts that need neither the screen nor the Accessibility API.
// Settings, reading the Claude app's session files and log, and the words shown
// in the menu. tests/logic-tests.swift builds this file on its own.

import Foundation

let appName = "RC Keeper"
let appBundleID = "io.github.wakeupjeff-ai.rc-keeper"
let executableName = "RCKeeper"
let claudeBundleID = "com.anthropic.claudefordesktop"
let projectPage = "https://github.com/WakeUpJeff-AI/claude-remote-control-keeper"

// MARK: - Language (Chinese when the system prefers it, English otherwise)

var useChinese = (Locale.preferredLanguages.first ?? "").hasPrefix("zh")
func L(_ zh: String, _ en: String) -> String { useChinese ? zh : en }

// MARK: - Where things are

struct Paths {
    var support: URL       // RC Keeper's own folder: settings, log, diagnostics
    var sessions: URL      // where the Claude app keeps its Claude Code sessions
    var claudeLog: URL     // the Claude app's own log

    var config: URL { support.appendingPathComponent("config.json") }
    var log: URL { support.appendingPathComponent("keeper.log") }
    var dump: URL { support.appendingPathComponent("ax-dump.txt") }

    static func real(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Paths {
        Paths(support: home.appendingPathComponent("Library/Application Support/\(appBundleID)"),
              sessions: home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions"),
              claudeLog: home.appendingPathComponent("Library/Logs/Claude/main.log"))
    }

    /// Everything inside one folder. Used by the tests, which never look at the real ones.
    static func inside(_ folder: URL) -> Paths {
        Paths(support: folder.appendingPathComponent("support"),
              sessions: folder.appendingPathComponent("sessions"),
              claudeLog: folder.appendingPathComponent("claude-main.log"))
    }
}

// MARK: - Settings file

/// Tunables, read from config.json when it exists, so they can be adjusted
/// after a Claude update without rebuilding (a rebuild needs the Accessibility
/// permission granted again).
struct Config {
    var launchDelay: TimeInterval = 12     // after Claude launches, before anything
    var readyWait: TimeInterval = 45       // how long Claude may take to show its window
    var networkWait: TimeInterval = 60     // how long to wait for a network after a reboot
    var quietWait: TimeInterval = 90       // how long to wait for a person typing in Claude
    var settle: TimeInterval = 2.5         // after opening a session, before looking
    var focusWait: TimeInterval = 8        // how long to wait for Claude to show it
    var verifyWait: TimeInterval = 12      // how long the switch may take to turn on
    var retryDelays: [TimeInterval] = [20, 60, 180, 600]   // waits before each retry round
    var switchLabels = ["remote control", "远程控制"]
    var railLabels = ["activity panel", "活动面板", "session rail", "session details", "会话详情"]   // shows the panel holding the switch
    var popoutLabels = ["keep window on top"]                          // only a pop-out window has this
    var onFailureCommand: [String] = []    // run with one more argument, the message, when sessions stay off

    static func load(from file: URL) -> Config {
        var c = Config()
        guard let data = try? Data(contentsOf: file),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return c }
        func usable(_ v: Double) -> Bool { v.isFinite && v >= 0 }
        func number(_ key: String, _ set: (Double) -> Void) { if let v = d[key] as? Double, usable(v) { set(v) } }
        func labels(_ key: String, _ set: ([String]) -> Void) {
            if let v = d[key] as? [String] { set(v.map { $0.lowercased() }) }
        }
        number("launchDelay") { c.launchDelay = $0 }
        number("readyWait") { c.readyWait = $0 }
        number("networkWait") { c.networkWait = $0 }
        number("quietWait") { c.quietWait = $0 }
        number("settle") { c.settle = $0 }
        number("focusWait") { c.focusWait = $0 }
        number("verifyWait") { c.verifyWait = $0 }
        if let v = d["retryDelays"] as? [Double] { c.retryDelays = v.filter(usable) }
        labels("switchLabels") { c.switchLabels = $0 }
        labels("railLabels") { c.railLabels = $0 }
        labels("popoutLabels") { c.popoutLabels = $0 }
        if let v = d["onFailureCommand"] as? [String] { c.onFailureCommand = v }
        return c
    }
}

// MARK: - Small switches the app remembers (paused, last result…)

/// UserDefaults in normal use; memory only in test mode, so a test leaves nothing behind.
final class Prefs {
    private let defaults: UserDefaults?
    private var memory: [String: Any] = [:]
    private let lock = NSLock()

    init(inMemory: Bool) { defaults = inMemory ? nil : UserDefaults.standard }

    private func value(_ key: String) -> Any? {
        if let defaults = defaults { return defaults.object(forKey: key) }
        lock.lock(); defer { lock.unlock() }
        return memory[key]
    }
    func bool(_ key: String) -> Bool { (value(key) as? NSNumber)?.boolValue ?? false }
    func double(_ key: String) -> Double { (value(key) as? NSNumber)?.doubleValue ?? 0 }
    func integer(_ key: String) -> Int { (value(key) as? NSNumber)?.intValue ?? 0 }
    func set(_ new: Any, _ key: String) {
        if let defaults = defaults { defaults.set(new, forKey: key); return }
        lock.lock(); defer { lock.unlock() }
        memory[key] = new
    }
}

// MARK: - Sessions

enum Outcome { case unknown, waiting, working, on, alreadyOn, skipped(String), failed(String) }

struct PinnedSession {
    let sessionID: String      // local_…
    let file: URL
    let title: String
    let lastFocusedAt: Double
    var outcome: Outcome = .unknown

    /// Nothing more to do for it.
    var isSettled: Bool {
        switch outcome { case .on, .alreadyOn, .skipped: return true; default: return false }
    }
    var failure: String? {
        if case .failed(let why) = outcome { return why }
        return nil
    }
}

/// Reads the pinned, unarchived sessions the Claude app keeps on this Mac, and
/// the session it showed last.
///
/// The session files can add up to tens of megabytes, so what was read from a
/// file is kept until that file changes. Use from one thread.
final class SessionReader {
    private struct Facts { let id: String; let title: String; let pinned: Bool; let focusedAt: Double }
    private struct Entry { let modified: Date?; let size: Int?; let facts: Facts? }

    let root: URL
    private var cache: [String: Entry] = [:]
    private(set) var filesParsedLastTime = 0     // for the tests

    init(root: URL) { self.root = root }

    func read() -> (pinned: [PinnedSession], lastFocused: String?) {
        var pinned: [PinnedSession] = []
        var lastFocused: (id: String, at: Double)?
        var seen = Set<String>()
        filesParsedLastTime = 0
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            cache = [:]
            return ([], nil)
        }
        for case let url as URL in walker {
            guard url.lastPathComponent.hasPrefix("local_"), url.pathExtension == "json" else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let key = url.path
            seen.insert(key)
            var entry = cache[key]
            if entry == nil || entry?.modified != values?.contentModificationDate || entry?.size != values?.fileSize
                || values?.contentModificationDate == nil {
                entry = Entry(modified: values?.contentModificationDate, size: values?.fileSize, facts: Self.parse(url))
                cache[key] = entry
                filesParsedLastTime += 1
            }
            guard let facts = entry?.facts else { continue }
            if facts.focusedAt > (lastFocused?.at ?? 0) { lastFocused = (facts.id, facts.focusedAt) }
            guard facts.pinned else { continue }
            pinned.append(PinnedSession(sessionID: facts.id, file: url, title: facts.title, lastFocusedAt: facts.focusedAt))
        }
        cache = cache.filter { seen.contains($0.key) }
        pinned.sort { $0.lastFocusedAt < $1.lastFocusedAt }   // most recent last, so the window ends near where it was
        return (pinned, lastFocused?.id)
    }

    /// nil for a file that is not a session, or is archived.
    private static func parse(_ url: URL) -> Facts? {
        guard let data = try? Data(contentsOf: url),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = d["sessionId"] as? String, (d["isArchived"] as? Bool) != true
        else { return nil }
        return Facts(id: id, title: d["title"] as? String ?? id,
                     pinned: (d["isStarred"] as? Bool) == true,
                     focusedAt: d["lastFocusedAt"] as? Double ?? 0)
    }
}

/// The link that makes the Claude app show one Claude Code session.
func sessionLink(_ sessionID: String) -> URL? {
    guard !sessionID.isEmpty,
          sessionID.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0) })
    else { return nil }
    return URL(string: "claude://claude.ai/epitaxy/\(sessionID)")
}

// MARK: - The Claude app's own log

private let claudeLogStamp: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

/// The lines Claude wrote to its own log since `since`; nil when the log
/// cannot be read (it may have been rotated or its format changed).
func claudeLogLines(since: Date, in file: URL) -> [String]? {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    let fromMiddle = size > 131_072
    try? handle.seek(toOffset: fromMiddle ? size - 131_072 : 0)
    let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
    let cutoff = claudeLogStamp.string(from: since.addingTimeInterval(-1))
    // Reading from the middle of the file starts inside a line; that piece is not one.
    return tail.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(fromMiddle ? 1 : 0).compactMap { line in
        guard line.count > 19, line.first?.isNumber == true, String(line.prefix(19)) >= cutoff else { return nil }
        return String(line)
    }
}

/// Whether Claude has shown the session since `since`: the session's file
/// carries a newer focus time, or Claude's own log says so.
func claudeShowed(_ session: PinnedSession, since: Date, log: URL) -> Bool {
    if let data = try? Data(contentsOf: session.file),
       let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let focused = d["lastFocusedAt"] as? Double, focused / 1000 >= since.timeIntervalSince1970 - 1 {
        return true
    }
    return claudeLogLines(since: since, in: log)?.contains { $0.contains("setFocusedSession: sessionId=\(session.sessionID)") } ?? false
}

/// After the switch was pressed: Claude's log names the session it connected.
/// True when it names sessions and this one is not among them.
func connectedAnotherSession(_ lines: [String]?, wanted sessionID: String) -> Bool {
    let connected = lines?.filter { $0.contains("Enabling remote control for session ") } ?? []
    return !connected.isEmpty && !connected.contains { $0.contains(sessionID) }
}

// MARK: - What counts as the Remote Control switch

func looksLikeSwitch(role: String, subrole: String, label: String, _ config: Config) -> Bool {
    config.switchLabels.contains(label)
        && (role == "AXSwitch" || subrole == "AXSwitch" || (role == "AXCheckBox" && subrole != "AXToggleButton"))
}

// MARK: - Words

private let logStamp: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "MM-dd HH:mm:ss"
    return f
}()

func stamp(_ date: Date = Date()) -> String { logStamp.string(from: date) }

/// "今天 02:18", "昨天 16:54", "11月13日 09:43"; in English "today 02:18", "yesterday 16:54", "Nov 13, 09:43".
func friendly(_ date: Date, calendar: Calendar = .current) -> String {
    let f = DateFormatter()
    f.calendar = calendar
    f.timeZone = calendar.timeZone
    f.locale = Locale(identifier: useChinese ? "zh_CN" : "en_US_POSIX")
    if calendar.isDateInToday(date) { f.dateFormat = useChinese ? "'今天' HH:mm" : "'today' HH:mm" }
    else if calendar.isDateInYesterday(date) { f.dateFormat = useChinese ? "'昨天' HH:mm" : "'yesterday' HH:mm" }
    else { f.dateFormat = useChinese ? "M月d日 HH:mm" : "MMM d, HH:mm" }
    return f.string(from: date)
}

func friendly(seconds: TimeInterval) -> String {
    if seconds < 60 { return L("\(Int(seconds)) 秒", "\(Int(seconds)) s") }
    let minutes = Int((seconds / 60).rounded())
    return L("\(minutes) 分钟", "\(minutes) min")
}

/// The menu's second line: when the last restore ran and how it went.
func lastResultLine(at: Double, done: Int, total: Int) -> String {
    guard at > 0 else { return L("还没有恢复过", "Nothing restored yet") }
    let when = friendly(Date(timeIntervalSince1970: at))
    if total == 0 { return L("上次：\(when)，当时没有置顶的 session", "Last: \(when), no pinned sessions then") }
    if done == total { return L("上次：\(when)，\(total) 个全部开启", "Last: \(when), all \(total) on") }
    return L("上次：\(when)，\(done)/\(total) 个开启，\(total - done) 个没成功",
             "Last: \(when), \(done) of \(total) on, \(total - done) not restored")
}

// MARK: - Log file

/// Adds one line; starts the file over once it passes `limit` bytes.
func appendLog(_ line: String, to file: URL, limit: Int = 200_000) {
    guard let data = "\(stamp()) \(line)\n".data(using: .utf8) else { return }
    if let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int, size > limit {
        try? FileManager.default.removeItem(at: file)
    }
    if let handle = try? FileHandle(forWritingTo: file) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: file)
    }
}

// MARK: - Telling the person when sessions stayed off

/// Runs the command from config.json with the message as its last argument.
/// Does not wait for it. Returns nil when it started, else why it did not.
func runFailureCommand(_ command: [String], message: String) -> String? {
    guard let program = command.first else { return "no command set" }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = Array(command.dropFirst()) + [message]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        return nil
    } catch {
        return error.localizedDescription
    }
}
