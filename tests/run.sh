#!/bin/zsh
# Builds and runs the logic checks. They work on made-up files in a temporary
# folder: no Claude app, no Accessibility permission and no window are involved,
# and the installed RC Keeper is not touched.
#
#   ./tests/run.sh
set -euo pipefail
cd "${0:A:h}/.."

work="$(mktemp -d "${TMPDIR:-/tmp}/rckeeper-tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work/data"

swiftc -swift-version 5 Sources/Logic.swift tests/LogicTests.swift -o "$work/logic-tests"
"$work/logic-tests" "$work/data"
