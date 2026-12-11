#!/bin/zsh
# Runs the built app in test mode against a stand-in app, to check the parts
# that react to Claude quitting and launching, and to count idle wake-ups.
#
# In test mode (RCKEEPER_TEST_DIR set) RC Keeper watches the stand-in instead
# of Claude, keeps all its files in a temporary folder, makes no Accessibility
# call, opens no claude:// link, saves no preference, and takes "the screen is
# locked" from a file in that folder instead of from the real screen. So this does not touch
# the Claude app, an installed RC Keeper, or any permission. What it cannot
# check is the real thing: finding and pressing the switch in Claude's window.
#
# While it runs, a second antenna icon shows in the menu bar, and the stand-in
# shows a plain icon in the Dock each time it is started.
#
#   ./tests/standin-check.sh               about 3 minutes
#   IDLE_SECONDS=300 ./tests/standin-check.sh   longer idle measurements
set -uo pipefail
unsetopt BG_NICE 2>/dev/null
cd "${0:A:h}/.."

BIN="build/RC Keeper.app/Contents/MacOS/RCKeeper"
[[ -x "$BIN" ]] || ./build.sh
IDLE="${IDLE_SECONDS:-60}"

work="$(mktemp -d "${TMPDIR:-/tmp}/rckeeper-standin.XXXXXX")"
work="${work:A}"
data="$work/data"
logfile="$data/support/keeper.log"
alerts="$work/alerts.txt"
keeper=0; standin=0
cleanup() {
  [[ $keeper -gt 0 ]] && kill $keeper 2>/dev/null
  pkill -f "$work/StandIn.app/Contents/MacOS/StandIn" 2>/dev/null
  [[ "${KEEP:-0}" == "1" ]] && echo "kept: $work" || rm -rf "$work"
}
trap cleanup EXIT

# A stand-in left running by an earlier, interrupted run would be mistaken for this one's.
if pkill -f "rckeeper-standin\.[A-Za-z0-9]*/StandIn.app/Contents/MacOS/StandIn" 2>/dev/null; then
  echo "note: stopped a stand-in left over from an earlier run"
  sleep 1
fi

# --- the stand-in app -------------------------------------------------------
S="$work/StandIn.app"
mkdir -p "$S/Contents/MacOS"
swiftc -O tests/StandIn.swift -o "$S/Contents/MacOS/StandIn" || exit 1
cat > "$S/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>RC Keeper Stand-In</string>
  <key>CFBundleIdentifier</key><string>io.github.wakeupjeff-ai.rc-keeper.test-target</string>
  <key>CFBundleExecutable</key><string>StandIn</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$S" 2>/dev/null

# --- made-up sessions and settings -------------------------------------------
mkdir -p "$data/support" "$data/sessions/group/space"
print -r -- '{"sessionId":"local_standin-one","title":"Stand-in session one","isArchived":false,"isStarred":true,"lastFocusedAt":1000}' \
  > "$data/sessions/group/space/local_standin-one.json"
# A focus time far in the future: counts as "Claude shows this one".
print -r -- '{"sessionId":"local_standin-two","title":"Stand-in session two","isArchived":false,"isStarred":true,"lastFocusedAt":4102444800000}' \
  > "$data/sessions/group/space/local_standin-two.json"
print -r -- '{"sessionId":"local_standin-three","title":"Not pinned","isArchived":false,"lastFocusedAt":500}' \
  > "$data/sessions/group/space/local_standin-three.json"
cat > "$data/support/config.json" <<JSON
{ "launchDelay": 2, "readyWait": 2, "networkWait": 2, "quietWait": 1, "settle": 0.3, "focusWait": 1,
  "verifyWait": 1, "retryDelays": [8],
  "onFailureCommand": ["/bin/sh", "-c", "printf '%s\\\\n' \"\$1\" >> \"\$0\"", "$alerts"] }
JSON

# --- helpers ---------------------------------------------------------------
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "  ok    $1"; }
fail() { bad=$((bad + 1)); echo "  FAIL  $1"; }
count() { local n; n=$(grep -c -- "$1" "$logfile" 2>/dev/null); echo "${n:-0}"; }
# expect <pattern> <how many by now> <seconds> <what>
expect() {
  local deadline=$((SECONDS + $3))
  while (( SECONDS <= deadline )); do
    if (( $(count "$1") >= $2 )); then pass "$4"; return 0; fi
    sleep 0.2
  done
  fail "$4  (waited $3 s for: $1)"
  return 1
}
wakeups() { top -l 1 -pid "$1" -stats idlew 2>/dev/null | tail -1 | tr -cd '0-9'; }
cputime() { ps -o time= -p "$1" 2>/dev/null | tr -d ' '; }
idle_report() {   # <label>
  local w0 w1 c0 c1
  w0=$(wakeups $keeper); c0=$(cputime $keeper)
  sleep "$IDLE"
  w1=$(wakeups $keeper); c1=$(cputime $keeper)
  if [[ -n "$w0" && -n "$w1" ]]; then
    echo "  idle  $1: $((w1 - w0)) idle wake-ups in $IDLE s (CPU time $c0 -> $c1)"
  else
    echo "  idle  $1: could not read the counter (top not allowed here)"
  fi
}
# Started the way the Dock starts an app, so that macOS announces the launch.
launch_standin() {
  local try
  standin=0
  open -g -n "$S" || { echo "  note  'open' is not allowed here; this check needs a normal Terminal"; return 1; }
  for try in {1..50}; do
    standin="$(pgrep -n -f "$S/Contents/MacOS/StandIn" 2>/dev/null || true)"
    [[ -n "$standin" ]] && return 0
    sleep 0.1
  done
  standin=0
  return 1
}

outside_before="$(ls -ld "$HOME/Library/Application Support/io.github.wakeupjeff-ai.rc-keeper" "$HOME/Library/Preferences/io.github.wakeupjeff-ai.rc-keeper.plist" 2>&1)"

# --- 1. start with no stand-in running ---------------------------------------
echo "1. RC Keeper starts in test mode; the stand-in is not running"
RCKEEPER_TEST_DIR="$data" RCKEEPER_TEST_TRUSTED=1 "$BIN" --no-prompt &
keeper=$!
expect "started .* accessibility granted, TEST MODE" 1 10 "started in test mode" || { echo "cannot go on"; exit 1; }
sleep 5
idle_report "waiting for a launch (stand-in not running)"

# --- 2. the stand-in launches -------------------------------------------------
echo "2. the stand-in launches: a restore pass is expected"
launch_standin || { echo "cannot start the stand-in"; exit 1; }
expect "claude is running (pid $standin)" 1 10 "launch noticed, exit watch set on pid $standin"
expect "pass scheduled in" 1 5 "pass scheduled"
if expect "pass started (auto): 2 session(s)" 1 20 "pass started for the 2 pinned sessions (the unpinned one is left out)"; then
  expect "test mode: link not opened for local_standin-one" 1 10 "session link built but not opened (test mode)"
  expect "failed: Stand-in session one" 1 10 "session one: reported as not shown by Claude"
  expect "failed: Stand-in session two" 1 10 "session two: counted as shown, then no switch found"
  expect "retry round 1: 2 session(s)" 1 20 "retry round after the wait"
  expect "pass ended: 0/2 settled" 1 20 "pass ended and counted 0 of 2"
  expect "alert sent through /bin/sh" 1 5 "failure command started"
  sleep 0.5
  if [[ "$(grep -c "Stand-in session one" "$alerts" 2>/dev/null)" == "1" ]] && grep -q "Stand-in session two" "$alerts"; then
    pass "failure command received one message naming both sessions"
  else
    fail "failure command output not as expected: $(cat "$alerts" 2>/dev/null)"
  fi
fi
sleep 3
idle_report "stand-in running, nothing to do"

# --- 3. the stand-in quits ------------------------------------------------------
echo "3. the stand-in quits"
kill $standin; t0=$SECONDS
expect "claude quit" 1 5 "quit noticed through the exit watch (within $((SECONDS - t0 + 1)) s)"

# --- 4. it launches again and quits during the wait before the retry round -------
echo "4. the stand-in launches again, then quits while the pass waits to retry"
launch_standin
expect "claude is running (pid $standin)" 1 10 "second launch noticed"
if expect "failed: Stand-in session two" 3 25 "second pass reached its retry wait"; then
  sleep 1
  kill $standin; t0=$SECONDS
  expect "stopped: Claude quit" 1 4 "waiting pass stopped at once when the stand-in quit"
  expect "claude quit" 2 4 "second quit noticed"
fi
(( $(count "not announced") == 0 )) && pass "no launch had to be caught by the fallback look" || echo "  note  a launch was caught by the fallback look (launch notice was late or missing)"

# --- 5. the screen counts as locked -------------------------------------------------
echo "5. the stand-in launches while the screen counts as locked"
lines_before="$(wc -l < "$alerts" 2>/dev/null | tr -d ' ')"
touch "$data/locked"
launch_standin
expect "screen is locked: 2 pinned session(s) wait for the unlock" 1 15 "locked screen: nothing attempted, sessions wait for the unlock"
sleep 8      # past the first look-again after the quit
(( $(count "screen is locked") == 1 )) && pass "said once; the look-again after a quit does not repeat it" || fail "the locked-screen notice was repeated"
[[ "$(wc -l < "$alerts" | tr -d ' ')" == "$((lines_before + 1))" ]] && pass "failure command told about the locked screen, once" || fail "expected one more message for the locked screen"
rm -f "$data/locked"

kill $keeper 2>/dev/null; wait $keeper 2>/dev/null; keeper=0
pkill -f "$work/StandIn.app/Contents/MacOS/StandIn" 2>/dev/null; sleep 1

# --- 6. without the permission ---------------------------------------------------
echo "6. RC Keeper starts without the permission while the stand-in runs"
: > "$alerts"
launch_standin
sleep 1
RCKEEPER_TEST_DIR="$data" "$BIN" --no-prompt &
keeper=$!
expect "accessibility NOT granted, TEST MODE" 1 10 "started without the permission"
expect "pass skipped: accessibility not granted" 1 10 "pass skipped, nothing attempted"
sleep 0.5
[[ "$(wc -l < "$alerts" | tr -d ' ')" == "1" ]] && pass "failure command told about the missing permission, once" || fail "expected one permission message, got: $(cat "$alerts" 2>/dev/null)"
kill $keeper $standin 2>/dev/null; wait $keeper 2>/dev/null; keeper=0; standin=0

outside_after="$(ls -ld "$HOME/Library/Application Support/io.github.wakeupjeff-ai.rc-keeper" "$HOME/Library/Preferences/io.github.wakeupjeff-ai.rc-keeper.plist" 2>&1)"
[[ "$outside_before" == "$outside_after" ]] && pass "nothing written outside the temporary folder (settings folder and preferences unchanged)" || fail "settings folder or preferences changed during the test"

echo
echo "log of the run:"
sed 's/^/    /' "$logfile"
echo
echo "stand-in check: $ok ok, $bad failed"
(( bad == 0 ))
