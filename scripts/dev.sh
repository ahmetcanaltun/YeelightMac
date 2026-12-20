#!/bin/bash
# The repeated chores of working on YeelightMac, each one command.
#
#   scripts/dev.sh gen          regenerate the Xcode project (after Project.swift changes)
#   scripts/dev.sh build        Release build, only errors/warnings/result printed
#   scripts/dev.sh test         app tests, only failures and the summary printed
#   scripts/dev.sh kit-test     YeelightKit tests (../YeelightKit)
#   scripts/dev.sh run          quit the running copy, launch the newest Release build
#   scripts/dev.sh restart      build, then run
#   scripts/dev.sh cpu [secs]   average/peak CPU of the running app (default 10 s)
#   scripts/dev.sh strings      catalogue keys with no Turkish translation
#   scripts/dev.sh check        gen + build + test + kit-test + strings: the gate before showing work
#
# Works from any worktree: paths are relative to the checkout this script sits in.
set -o pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 1

ws=YeelightMac.xcworkspace
scheme=YeelightMac
# One DerivedData per checkout, so parallel worktrees never share build products.
dd="$root/.build/DerivedData"
app="$dd/Build/Products/Release/YeelightMac.app"
xcb=(xcodebuild -workspace "$ws" -scheme "$scheme" -destination 'platform=macOS' -derivedDataPath "$dd")

gen() { tuist generate --no-open >/dev/null 2>&1 || { echo "tuist generate FAILED" >&2; return 1; }; }
need_project() { [ -d "$ws" ] || gen; }

build() {
  need_project || return 1
  "${xcb[@]}" -configuration Release build 2>&1 \
    | grep -E "^/.*(error|warning):|BUILD (SUCCEEDED|FAILED)" | sort -u
}

test_app() {
  need_project || return 1
  "${xcb[@]}" test 2>&1 \
    | grep -E "error:|failed|Executed [0-9]+ tests|TEST (SUCCEEDED|FAILED)" \
    | grep -vE "^Test Suite|DVT|CoreSimulator|CoreDevice|xcodebuild\[|^Details:" | sort -u | tail -25
}

kit_test() {
  (cd ../YeelightKit && swift test 2>&1 | grep -E "error:|failed|Executed [0-9]+ tests" | sort -u | tail -15)
}

run() {
  # A stale copy keeps its TCP connections; the device only allows four.
  pkill -x YeelightMac && sleep 1
  [ -d "$app" ] || { echo "no Release build at $app — run: scripts/dev.sh build" >&2; return 1; }
  open "$app" && echo "launched $app"
}

cpu() {
  local secs=${1:-10} pid
  pid=$(pgrep -x YeelightMac) || { echo "YeelightMac is not running" >&2; return 1; }
  for _ in $(seq "$secs"); do ps -p "$pid" -o %cpu= ; sleep 1; done \
    | awk '{s+=$1; if($1>m)m=$1} END {printf "pid '"$pid"': avg %.1f%%  peak %.1f%%  over %d s\n", s/NR, m, NR}'
}

strings() {
  jq -r '.strings | to_entries[]
         | select(.value.shouldTranslate != false)
         | select(.value.localizations.tr == null)
         | .key' Sources/YeelightMac/Resources/Localizable.xcstrings \
    | sed 's/^/missing tr: /'
}

check() {
  echo "== gen";      gen || return 1
  echo "== build";    build | tail -15; [ "${PIPESTATUS[0]}" = 0 ] || true
  echo "== test";     test_app
  echo "== kit-test"; kit_test
  echo "== strings";  strings | head -40
}

case "$1" in
  gen) gen ;;
  build) build ;;
  test) test_app ;;
  kit-test) kit_test ;;
  run) run ;;
  restart) build && run ;;
  cpu) cpu "$2" ;;
  strings) strings ;;
  check) check ;;
  *) sed -n '2,14p' "$0"; exit 1 ;;
esac
