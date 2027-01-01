#!/bin/bash
# Which T3 Code does macOS open when it goes by the identifier both apps share? Asked with the
# official app beside this build, moved out of Applications, and moved out under another name.
# Usage: one-app.sh <official.zip>
set +e -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
official="/Applications/T3 Code (Beta).app"
lp="/Applications/T3 Code (LP unofficial).app"
kept="$HOME/t3code-lp/official-app"
failures=0
ok() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; failures=$((failures + 1)); }

cat > "$RUNNER_TEMP/who.swift" <<'SWIFT'
import AppKit
let id = "com.t3tools.t3code"
let all = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).map(\.path)
print("known: " + (all.isEmpty ? "none" : all.joined(separator: " | ")))
print("first: " + (NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path ?? "none"))
print("link:  " + (NSWorkspace.shared.urlForApplication(toOpen: URL(string: "t3code://x")!)?.path ?? "none"))
SWIFT
swiftc -o "$RUNNER_TEMP/who" "$RUNNER_TEMP/who.swift" || exit 1
who() {
  echo; echo "=== $1"
  sleep 15
  "$RUNNER_TEMP/who" | tee "$RUNNER_TEMP/who.txt"
  echo "spotlight: $(mdfind "kMDItemCFBundleIdentifier == 'com.t3tools.t3code'" | paste -sd'|' -)"
}
knows_old() { grep -v "LP unofficial).app$" "$RUNNER_TEMP/who.txt" | grep -q "Beta" || grep -q "Beta" "$RUNNER_TEMP/who.txt"; }

mkdir -p "$HOME/.t3/userdata"
cp scripts/fixtures/desktop-launch/statev2.sqlite "$HOME/.t3/userdata/statev2.sqlite"
ditto -x -k "$1" /Applications
bash "$here/install.sh" || exit 1

who "both in Applications"
knows_old && ok "with both there, macOS knows the old one under the same identifier" || bad "expected both"

mkdir -p "$kept"
mv "$official" "$kept/"
who "the old one in the home folder, still ending in .app"
knows_old && echo "RESULT  a kept .app can still be opened" || echo "RESULT  a kept .app is not known"

mv "$kept/T3 Code (Beta).app" "$kept/T3 Code (Beta).app.kept"
who "the old one in the home folder, ending in .app.kept"
knows_old && bad "macOS still knows the old one" || ok "macOS knows only this build"
codesign --verify --deep --strict "$kept/T3 Code (Beta).app.kept" && ok "the kept one is whole" || bad "the kept one is whole"
perl -e 'alarm shift; exec @ARGV' 20 open "$kept/T3 Code (Beta).app.kept"
echo "opening it answered $?"
sleep 5
pgrep -f "T3 Code \(Beta\)" >/dev/null && bad "the kept one started" || ok "opening the kept one starts nothing"

echo; echo "=== Undo, with the old one out of Applications"
bash "$here/install.sh" --undo
[[ -d "$official" ]] && codesign --verify --deep --strict "$official" && ok "the old one is back in Applications, whole" || bad "the old one is back"
[[ ! -e "$lp" ]] && ok "this build is out of Applications" || bad "this build is out of Applications"
[[ -d "$kept/T3 Code (Beta).app.kept" ]] && ok "the kept one stays" || bad "the kept one stays"
perl -e 'alarm shift; exec @ARGV' 40 open "$official"
for _ in $(seq 1 40); do lsof -t "$HOME/.t3/userdata/statev2.sqlite" >/dev/null 2>&1 && break; sleep 1; done
lsof -t "$HOME/.t3/userdata/statev2.sqlite" >/dev/null 2>&1 && ok "the old one opens on the data that came back" || bad "the old one opens"
pkill -f "T3 Code \(Beta\)"
sleep 3

echo; echo "=== Undo once more"
bash "$here/install.sh" --undo && bad "a second undo should stop" || ok "a second undo stops"
echo; echo "$failures failed"
exit $((failures > 0))
