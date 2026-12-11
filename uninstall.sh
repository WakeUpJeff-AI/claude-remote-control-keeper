#!/bin/zsh
# Removes RC Keeper: its "Open at Login" entry, the app, its Accessibility
# permission record, its settings and its log. Touches nothing of the Claude app.
#
#   ./uninstall.sh
#   INSTALL_DIR=/some/folder ./uninstall.sh    if it was installed somewhere else
set -uo pipefail

BUNDLE_ID="io.github.wakeupjeff-ai.rc-keeper"

bundle_id_of() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }

# Quits running copies of this app only; see install.sh.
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

typeset -U places
places=("${INSTALL_DIR:-$HOME/Applications}" "$HOME/Applications" "/Applications")

# The login item can only be taken back by the app itself, so do that first.
for dir in $places; do
  app="$dir/RC Keeper.app"
  if [[ -d "$app" && "$(bundle_id_of "$app")" == "$BUNDLE_ID" ]]; then
    "$app/Contents/MacOS/RCKeeper" --unregister-login 2>/dev/null || true
  fi
done

quit_running_copies

for dir in $places; do
  app="$dir/RC Keeper.app"
  [[ -d "$app" ]] || continue
  if [[ "$(bundle_id_of "$app")" == "$BUNDLE_ID" ]]; then
    rm -rf "$app" && echo "Removed: $app"
  else
    echo "Left alone (a different app with the same name): $app"
  fi
done

tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 && echo "Removed the Accessibility permission record"
defaults delete "$BUNDLE_ID" >/dev/null 2>&1 && echo "Removed preferences"
support="$HOME/Library/Application Support/$BUNDLE_ID"
if [[ -d "$support" ]]; then
  rm -rf "$support" && echo "Removed settings and log: $support"
fi
echo "Done."
