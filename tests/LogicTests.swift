// Checks for Sources/Logic.swift. Built and run by tests/run.sh.
//
// Everything here works on made-up files inside one temporary folder. It never
// reads the real Claude folders, uses no Accessibility API and opens no window.

import Foundation

var passed = 0
var failures: [String] = []

func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if ok { passed += 1 } else { failures.append("line \(line): \(what)") }
}

func equal<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
    check(a == b, "\(what): got \(a), expected \(b)", line: line)
}

let fm = FileManager.default

func write(_ object: Any, to url: URL) {
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: object).write(to: url)
}

func writeText(_ text: String, to url: URL) {
    try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.data(using: .utf8)!.write(to: url)
}

@main
enum LogicTests {
    static func main() {
        guard CommandLine.arguments.count == 2 else {
            print("usage: logic-tests <empty temporary folder>")
            exit(2)
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let paths = Paths.inside(folder)
        try! fm.createDirectory(at: paths.support, withIntermediateDirectories: true)

        testPaths()
        testConfig(paths)
        testSessions(paths)
        testSessionLink()
        testClaudeLog(paths)
        testSwitchRule()
        testWords()
        testLogFile(paths)
        testPrefs()
        testFailureCommand(folder)

        if failures.isEmpty {
            print("logic tests: all \(passed) checks passed")
        } else {
            print("logic tests: \(failures.count) FAILED, \(passed) passed")
            failures.forEach { print("  ✗ \($0)") }
            exit(1)
        }
    }

    static func testPaths() {
        let home = URL(fileURLWithPath: "/Volumes/Other/someone", isDirectory: true)
        let real = Paths.real(home: home)
        equal(real.support.path, "/Volumes/Other/someone/Library/Application Support/io.github.wakeupjeff-ai.rc-keeper", "own folder follows the home folder")
        equal(real.sessions.path, "/Volumes/Other/someone/Library/Application Support/Claude/claude-code-sessions", "Claude's sessions folder")
        equal(real.claudeLog.path, "/Volumes/Other/someone/Library/Logs/Claude/main.log", "Claude's log")
        equal(real.config.lastPathComponent, "config.json", "settings file name")
        let inside = Paths.inside(URL(fileURLWithPath: "/x/y", isDirectory: true))
        check(inside.support.path.hasPrefix("/x/y/") && inside.sessions.path.hasPrefix("/x/y/") && inside.claudeLog.path.hasPrefix("/x/y/"),
              "test paths stay inside the test folder")
    }

    static func testConfig(_ paths: Paths) {
        let missing = Config.load(from: paths.support.appendingPathComponent("nope.json"))
        equal(missing.launchDelay, 12, "default launch delay")
        equal(missing.retryDelays, [20, 60, 180, 600], "default retry waits")
        equal(missing.switchLabels, ["remote control", "远程控制"], "default switch names")
        check(missing.onFailureCommand.isEmpty, "no failure command by default")

        write(["launchDelay": 3, "settle": 0.5, "verifyWait": -4, "readyWait": "soon",
               "retryDelays": [1, 2.5, -1], "switchLabels": ["Remote Access", "REMOTE"],
               "railLabels": ["Side Panel"], "popoutLabels": ["Pin Window"],
               "onFailureCommand": ["/bin/echo", "hi"], "somethingElse": true], to: paths.config)
        let c = Config.load(from: paths.config)
        equal(c.launchDelay, 3, "whole number read")
        equal(c.settle, 0.5, "fraction read")
        equal(c.verifyWait, 12, "negative number ignored")
        equal(c.readyWait, 45, "wrong type ignored")
        equal(c.networkWait, 60, "absent key keeps default")
        equal(c.retryDelays, [1, 2.5], "negative retry wait dropped")
        equal(c.switchLabels, ["remote access", "remote"], "labels lowercased")
        equal(c.railLabels, ["side panel"], "panel labels replaced")
        equal(c.popoutLabels, ["pin window"], "pop-out labels replaced")
        equal(c.onFailureCommand, ["/bin/echo", "hi"], "failure command read")

        writeText("{ not json", to: paths.config)
        equal(Config.load(from: paths.config).launchDelay, 12, "broken file falls back to defaults")
        writeText("[1,2,3]", to: paths.config)
        equal(Config.load(from: paths.config).launchDelay, 12, "a list instead of an object falls back to defaults")
        try? fm.removeItem(at: paths.config)
    }

    static func testSessions(_ paths: Paths) {
        let reader = SessionReader(root: paths.sessions)
        equal(reader.read().pinned.count, 0, "no sessions folder, no sessions")

        let group = paths.sessions.appendingPathComponent("aaaa/bbbb")
        func file(_ name: String) -> URL { group.appendingPathComponent(name) }
        write(["sessionId": "local_old", "title": "Old pinned", "isArchived": false, "isStarred": true, "lastFocusedAt": 1000], to: file("local_old.json"))
        write(["sessionId": "local_new", "title": "New pinned", "isArchived": false, "isStarred": true, "lastFocusedAt": 3000], to: file("local_new.json"))
        write(["sessionId": "local_never", "isArchived": false, "isStarred": true], to: file("local_never.json"))
        write(["sessionId": "local_archived", "title": "Archived", "isArchived": true, "isStarred": true, "lastFocusedAt": 9000], to: file("local_archived.json"))
        write(["sessionId": "local_plain", "title": "Not pinned", "isArchived": false, "lastFocusedAt": 5000], to: file("local_plain.json"))
        write(["sessionId": "local_unstar", "title": "Unpinned again", "isArchived": false, "isStarred": false, "lastFocusedAt": 10], to: file("local_unstar.json"))
        write(["title": "No id", "isStarred": true], to: file("local_noid.json"))
        write(["sessionId": "remote_x", "title": "Wrong file name", "isStarred": true], to: file("remote_x.json"))
        writeText("{ broken", to: file("local_broken.json"))
        writeText("not a session", to: file("local_notes.txt"))
        write(["sessionId": "local_other", "title": "Other folder", "isArchived": false, "isStarred": true, "lastFocusedAt": 2000],
              to: paths.sessions.appendingPathComponent("cccc/dddd/local_other.json"))

        var read = reader.read()
        equal(read.pinned.map { $0.sessionID }, ["local_never", "local_old", "local_other", "local_new"], "pinned, unarchived, oldest focus first")
        equal(read.pinned.first { $0.sessionID == "local_never" }?.title, "local_never", "a session without a title shows its id")
        equal(read.pinned.last?.title, "New pinned", "title read")
        equal(read.lastFocused, "local_plain", "the session shown last may be an unpinned one; archived ones do not count")
        equal(reader.filesParsedLastTime, 9, "first read parses every local_*.json")

        read = reader.read()
        equal(read.pinned.count, 4, "second read gives the same")
        equal(reader.filesParsedLastTime, 0, "unchanged files are not parsed again")

        // Pin one more; unpin another. Only those two files are parsed again.
        Thread.sleep(forTimeInterval: 1.1)      // some file systems keep whole seconds
        write(["sessionId": "local_plain", "title": "Now pinned", "isArchived": false, "isStarred": true, "lastFocusedAt": 5000], to: file("local_plain.json"))
        write(["sessionId": "local_old", "title": "Old pinned", "isArchived": false, "isStarred": false, "lastFocusedAt": 1000], to: file("local_old.json"))
        read = reader.read()
        equal(read.pinned.map { $0.sessionID }, ["local_never", "local_other", "local_new", "local_plain"], "pin and unpin are picked up")
        equal(reader.filesParsedLastTime, 2, "only changed files are parsed again")

        // A change that leaves the file the same size is still noticed, by its date.
        let other = paths.sessions.appendingPathComponent("cccc/dddd/local_other.json")
        let sizeBefore = (try? fm.attributesOfItem(atPath: other.path)[.size] as? Int) ?? -1
        Thread.sleep(forTimeInterval: 1.1)
        write(["sessionId": "local_other", "title": "Other folde", "isArchived": false, "isStarred": false, "lastFocusedAt": 2000], to: other)
        equal((try? fm.attributesOfItem(atPath: other.path)[.size] as? Int) ?? -2, sizeBefore, "test set-up: same size after the change")
        read = reader.read()
        equal(read.pinned.map { $0.sessionID }, ["local_never", "local_new", "local_plain"], "a same-size change is picked up")
        equal(reader.filesParsedLastTime, 1, "and only that file is parsed again")

        try! fm.removeItem(at: file("local_new.json"))
        read = reader.read()
        equal(read.pinned.map { $0.sessionID }, ["local_never", "local_plain"], "a deleted session disappears")

        var s = read.pinned[0]
        check(!s.isSettled && s.failure == nil, "a fresh session is neither settled nor failed")
        s.outcome = .failed("why")
        check(!s.isSettled && s.failure == "why", "failed is not settled and keeps its reason")
        for outcome in [Outcome.on, .alreadyOn, .skipped("x")] { s.outcome = outcome; check(s.isSettled, "on, already on and skipped are settled") }
        for outcome in [Outcome.waiting, .working, .unknown] { s.outcome = outcome; check(!s.isSettled, "waiting, working and unknown are not settled") }
    }

    static func testSessionLink() {
        equal(sessionLink("local_0a1b2c3d-1111-2222-3333-444455556666")?.absoluteString,
              "claude://claude.ai/epitaxy/local_0a1b2c3d-1111-2222-3333-444455556666", "link for a normal id")
        check(sessionLink("") == nil, "no link for an empty id")
        check(sessionLink("local_1?x=1") == nil, "no link for an id with a query")
        check(sessionLink("../settings") == nil, "no link for an id with a path")
        check(sessionLink("local 1") == nil, "no link for an id with a space")
    }

    static func testClaudeLog(_ paths: Paths) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let now = Date()
        func at(_ offset: TimeInterval) -> String { f.string(from: now.addingTimeInterval(offset)) }

        check(claudeLogLines(since: now, in: paths.claudeLog) == nil, "a missing log reads as unknown")
        writeText("""
        \(at(-600)) [info] LocalSessions.setFocusedSession: sessionId=local_before
        \(at(-600)) [info] Enabling remote control for session local_before
            continuation line without a time
        \(at(5)) [info] [CCD] LocalSessions.setFocusedSession: sessionId=local_a
        \(at(6)) [info] Enabling remote control for session local_a
        \(at(7)) [info] LocalSessions.setFocusedSession: sessionId=null

        """, to: paths.claudeLog)
        let lines = claudeLogLines(since: now, in: paths.claudeLog) ?? []
        equal(lines.count, 3, "only timed lines since the moment asked for")
        check(lines.allSatisfy { !$0.contains("local_before") }, "older lines are left out")

        func session(_ id: String, focusedAt: Double?) -> PinnedSession {
            let url = paths.sessions.appendingPathComponent("log-test/\(id).json")
            var d: [String: Any] = ["sessionId": id, "isArchived": false, "isStarred": true]
            if let focusedAt = focusedAt { d["lastFocusedAt"] = focusedAt }
            write(d, to: url)
            return PinnedSession(sessionID: id, file: url, title: id, lastFocusedAt: focusedAt ?? 0)
        }
        let nowMs = now.timeIntervalSince1970 * 1000
        check(claudeShowed(session("local_a", focusedAt: nil), since: now, log: paths.claudeLog), "shown: Claude's log names it")
        check(!claudeShowed(session("local_before", focusedAt: nowMs - 600_000), since: now, log: paths.claudeLog), "not shown: only an older log line and an older focus time")
        check(claudeShowed(session("local_b", focusedAt: nowMs + 2000), since: now, log: paths.claudeLog), "shown: its file carries a newer focus time")
        check(!claudeShowed(session("local_c", focusedAt: nil), since: now, log: paths.claudeLog), "not shown: nothing says so")
        check(!claudeShowed(session("local_c", focusedAt: nil), since: now, log: paths.support.appendingPathComponent("no.log")), "not shown when the log is missing")

        check(!connectedAnotherSession(nil, wanted: "local_a"), "unreadable log: no objection")
        check(!connectedAnotherSession(["12:00 something else"], wanted: "local_a"), "log names no session: no objection")
        check(!connectedAnotherSession(lines, wanted: "local_a"), "log names this session: fine")
        check(connectedAnotherSession(lines, wanted: "local_z"), "log names only another session: objection")
        check(!connectedAnotherSession(lines + ["x Enabling remote control for session local_z"], wanted: "local_z"), "log names both: fine")

        // Only the end of a long log is read.
        let filler = String(repeating: "\(at(-900)) [info] filler line that is of no interest to anyone at all\n", count: 3000)
        writeText(filler + "\(at(3)) [info] LocalSessions.setFocusedSession: sessionId=local_tail\n", to: paths.claudeLog)
        let tail = claudeLogLines(since: now, in: paths.claudeLog) ?? []
        equal(tail.count, 1, "long log: the recent line at the end is found")
        try? fm.removeItem(at: paths.claudeLog)
    }

    static func testSwitchRule() {
        let c = Config()
        check(looksLikeSwitch(role: "AXSwitch", subrole: "", label: "remote control", c), "a switch named Remote Control")
        check(looksLikeSwitch(role: "AXCheckBox", subrole: "AXSwitch", label: "remote control", c), "a checkbox that is a switch")
        check(looksLikeSwitch(role: "AXCheckBox", subrole: "", label: "远程控制", c), "the Chinese name")
        check(!looksLikeSwitch(role: "AXCheckBox", subrole: "AXToggleButton", label: "remote control", c), "a toggle button is not the switch")
        check(!looksLikeSwitch(role: "AXButton", subrole: "", label: "remote control", c), "a plain button is not the switch")
        check(!looksLikeSwitch(role: "AXSwitch", subrole: "", label: "keep window on top", c), "another switch is not it")
        check(!looksLikeSwitch(role: "AXSwitch", subrole: "", label: "remote control settings", c), "the name must match whole")
        var custom = Config()
        custom.switchLabels = ["remote access"]
        check(looksLikeSwitch(role: "AXSwitch", subrole: "", label: "remote access", custom), "a renamed switch, set in config.json")
        check(!looksLikeSwitch(role: "AXSwitch", subrole: "", label: "remote control", custom), "the old name no longer counts then")
    }

    static func testWords() {
        let was = useChinese
        defer { useChinese = was }

        useChinese = true
        equal(L("中", "en"), "中", "Chinese chosen")
        equal(friendly(seconds: 20), "20 秒", "seconds, Chinese")
        equal(friendly(seconds: 180), "3 分钟", "minutes, Chinese")
        equal(lastResultLine(at: 0, done: 0, total: 0), "还没有恢复过", "never restored, Chinese")
        check(lastResultLine(at: Date().timeIntervalSince1970, done: 5, total: 5).hasSuffix("5 个全部开启"), "all on, Chinese")
        check(lastResultLine(at: Date().timeIntervalSince1970, done: 4, total: 6).hasSuffix("4/6 个开启，2 个没成功"), "some failed, Chinese")
        check(lastResultLine(at: Date().timeIntervalSince1970, done: 0, total: 0).hasSuffix("当时没有置顶的 session"), "nothing pinned, Chinese")
        check(friendly(Date()).hasPrefix("今天 "), "today, Chinese")
        check(friendly(Date().addingTimeInterval(-86_400)).hasPrefix("昨天 "), "yesterday, Chinese")

        useChinese = false
        equal(L("中", "en"), "en", "English chosen")
        equal(friendly(seconds: 59), "59 s", "seconds, English")
        equal(friendly(seconds: 600), "10 min", "minutes, English")
        equal(lastResultLine(at: 0, done: 0, total: 0), "Nothing restored yet", "never restored, English")
        check(lastResultLine(at: Date().timeIntervalSince1970, done: 4, total: 6).hasSuffix("4 of 6 on, 2 not restored"), "some failed, English")
        check(friendly(Date()).hasPrefix("today "), "today, English")

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let longAgo = Date(timeIntervalSince1970: 1_763_026_980)      // 2025-11-13 09:43 UTC
        equal(friendly(longAgo, calendar: utc), "Nov 13, 09:43", "older date, English")
        useChinese = true
        equal(friendly(longAgo, calendar: utc), "11月13日 09:43", "older date, Chinese")

        check(stamp(Date(timeIntervalSince1970: 0)).count == 14, "log time stamp has a fixed width")
    }

    static func testLogFile(_ paths: Paths) {
        let file = paths.support.appendingPathComponent("test.log")
        appendLog("first", to: file)
        appendLog("second", to: file)
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        equal(text.split(separator: "\n").count, 2, "two lines appended")
        check(text.hasSuffix(" second\n"), "newest line last")
        appendLog(String(repeating: "x", count: 400), to: file, limit: 300)      // still under the limit when checked
        appendLog("after the limit", to: file, limit: 300)
        text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        equal(text.split(separator: "\n").count, 1, "the file starts over once it is past the limit")
        check(text.hasSuffix(" after the limit\n"), "and keeps the newest line")
    }

    static func testPrefs() {
        let prefs = Prefs(inMemory: true)
        check(!prefs.bool("paused") && prefs.double("lastAt") == 0 && prefs.integer("lastDone") == 0, "unset values read as off and zero")
        prefs.set(true, "paused"); prefs.set(12.5, "lastAt"); prefs.set(3, "lastDone")
        check(prefs.bool("paused") && prefs.double("lastAt") == 12.5 && prefs.integer("lastDone") == 3, "values kept in memory")
        check(UserDefaults.standard.object(forKey: "paused") == nil, "nothing written to real preferences")
    }

    static func testFailureCommand(_ folder: URL) {
        check(runFailureCommand([], message: "m") != nil, "no command: reported, nothing run")
        check(runFailureCommand(["/nonexistent/program"], message: "m") != nil, "a missing program is reported")

        let out = folder.appendingPathComponent("alert.txt")
        let message = "RC Keeper：2 个没恢复 — it's \"quoted\" $HOME; `x`"
        let problem = runFailureCommand(["/bin/sh", "-c", "printf '%s|%s' \"$1\" \"$2\" > \"$0\"", out.path, "extra"], message: message)
        check(problem == nil, "a real program starts")
        var got = ""
        for _ in 0..<50 {
            got = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            if got.contains("|") && got.hasSuffix("`x`") { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        equal(got, "extra|\(message)", "the message arrives whole, as the last argument, after the command's own")
    }
}
