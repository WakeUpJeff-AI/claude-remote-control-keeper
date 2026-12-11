#!/bin/zsh
# Builds RC Keeper on this Mac, installs it, starts it and adds it to
# "Open at Login". Safe to run again after an update.
#
#   ./install.sh                          install to ~/Applications
#   INSTALL_DIR=/Applications ./install.sh
#   NO_LOGIN_ITEM=1 ./install.sh          start it, but do not add it to "Open at Login"
#   NO_LAUNCH=1 ./install.sh              only build and copy; start nothing, change no setting
#
# A rebuilt app is a new app to macOS (there is no Apple Developer ID), so the
# Accessibility permission has to be granted again after every install. This
# script clears RC Keeper's own stale permission record first, and the app then
# brings up the system's prompt by itself. RCKEEPER_SKIP_RESET=1 leaves the
# record alone.
set -euo pipefail
cd "${0:A:h}"

BUNDLE_ID="io.github.wakeupjeff-ai.rc-keeper"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
TARGET="$INSTALL_DIR/RC Keeper.app"

bundle_id_of() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }

# Quits running copies of this app, wherever they were started from. A process
# with the same name that belongs to some other app is left alone.
quit_running_copies() {
  local pid exe app try
  for pid in $(pgrep -x RCKeeper 2>/dev/null || true); do
    exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    app="${exe%/Contents/MacOS/RCKeeper}"
    if [[ -n "$exe" && "$app" != "$exe" && "$(bundle_id_of "$app")" == "$BUNDLE_ID" ]]; then
      kill "$pid" 2>/dev/null || true
      for try in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
    fi
  done
}

# Never overwrite something that is not this app.
if [[ -e "$TARGET" && "$(bundle_id_of "$TARGET")" != "$BUNDLE_ID" ]]; then
  echo "There is already an \"RC Keeper.app\" in $INSTALL_DIR that is not this app" >&2
  echo "(its identifier is \"$(bundle_id_of "$TARGET")\"). Nothing was changed." >&2
  echo "Quit and remove that one first, or choose another place:  INSTALL_DIR=/some/folder ./install.sh" >&2
  exit 1
fi

./build.sh

quit_running_copies
mkdir -p "$INSTALL_DIR"
rm -rf "$TARGET"
ditto "build/RC Keeper.app" "$TARGET"
echo "Installed: $TARGET"

if [[ "${NO_LAUNCH:-0}" == "1" ]]; then
  exit 0
fi

if [[ "${RCKEEPER_SKIP_RESET:-0}" != "1" ]]; then
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
fi
if [[ "${NO_LOGIN_ITEM:-0}" == "1" ]]; then
  open "$TARGET"
else
  open "$TARGET" --args --register-login
fi

cat <<'NOTE'

装好了。还有一件事要你自己做：
  1. 系统会弹出「辅助功能」授权提示 → 点「打开系统设置」→ 把 RC Keeper 的开关打开。
     没看到弹窗的话：点菜单栏的天线图标 →「授予『辅助功能』权限…」。
  2. 打开后几秒内，天线图标上的斜线会消失。之后在 Claude 里把想保持 Remote Control 的 session 置顶就行。

Installed. One thing left for you: allow RC Keeper under System Settings >
Privacy & Security > Accessibility. The slash on the antenna icon then goes away.
NOTE
