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

register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
starts() { # path: does opening it start the old app?
  perl -e 'alarm shift; exec @ARGV' 30 open "$1" 2>&1 | head -2
  for _ in $(seq 1 15); do pgrep -f "T3 Code \(Beta\)[^/]*/Contents/MacOS/" >/dev/null && break; sleep 1; done
  if pgrep -f "T3 Code \(Beta\)[^/]*/Contents/MacOS/" >/dev/null; then
    pkill -f "T3 Code \(Beta\)"; sleep 4; return 0
  fi
  return 1
}

# A Mac learns an app when it is first opened or seen in Finder; a cloud Mac has seen neither yet.
"$register" -f "$official" "$lp"
who "both in Applications"
knows_old && ok "with both there, macOS knows the old one under the same identifier" || bad "expected both"
starts "$official" && ok "the old one starts" || bad "the old one starts"

mkdir -p "$kept"
mv "$official" "$kept/"
who "the old one in the home folder, still ending in .app"
knows_old && echo "RESULT  .app in the home folder: macOS still goes to it" || echo "RESULT  .app in the home folder: macOS no longer goes to it"
starts "$kept/T3 Code (Beta).app" && echo "RESULT  .app in the home folder: starts when opened" || echo "RESULT  .app in the home folder: does not start"

mv "$kept/T3 Code (Beta).app" "$kept/T3 Code (Beta).app.kept"
who "the old one in the home folder, ending in .app.kept"
knows_old && echo "RESULT  .app.kept: macOS still goes to it" || echo "RESULT  .app.kept: macOS no longer goes to it"
starts "$kept/T3 Code (Beta).app.kept" && echo "RESULT  .app.kept: starts when opened" || echo "RESULT  .app.kept: does not start"

mv "$kept/T3 Code (Beta).app.kept" "$kept/T3 Code (Beta).app"
# A Finder tag and comment, which the Finder's own zip carries along.
xattr -wx com.apple.FinderInfo "0000000000000000000C00000000000000000000000000000000000000000000" "$kept/T3 Code (Beta).app"
xattr -w com.apple.metadata:kMDItemFinderComment "old one" "$kept/T3 Code (Beta).app"
# The Finder's Compress is Archive Utility; opening a folder with it makes the same zip.
open -a "Archive Utility" "$kept/T3 Code (Beta).app"
for _ in $(seq 1 60); do ls "$kept"/*.zip >/dev/null 2>&1 && ! pgrep -x "Archive Utility" >/dev/null && break; sleep 1; done
sleep 3
ls -l "$kept"
if ! ls "$kept"/*.zip >/dev/null 2>&1; then
  echo "RESULT  Archive Utility made no zip here; using the command Apple's manual gives as the same"
  ditto -c -k --sequesterRsrc --keepParent "$kept/T3 Code (Beta).app" "$kept/T3 Code (Beta).app.zip"
fi
unzip -l "$kept"/*.zip | grep -c __MACOSX | sed 's/^/__MACOSX entries in the zip: /'
mkdir -p "$HOME/.Trash"
mv "$kept/T3 Code (Beta).app" "$HOME/.Trash/"
who "the old one as a zip, and its app in the Trash"
knows_old && echo "RESULT  Trash: macOS still goes to it" || echo "RESULT  Trash: macOS no longer goes to it"
starts "$HOME/.Trash/T3 Code (Beta).app" && echo "RESULT  Trash: starts when opened" || echo "RESULT  Trash: does not start"
"$register" -u "$HOME/.Trash/T3 Code (Beta).app"
who "the same, after macOS is told to forget the one in the Trash"
knows_old && bad "macOS still knows the old one" || ok "macOS knows only this build"

echo; echo "=== Undo, with the old one kept as a zip"
bash "$here/install.sh" --undo
[[ -d "$official" ]] && codesign --verify --deep "$official" && ok "the old one is back in Applications, whole" || bad "the old one is back"
spctl -a -vv "$official" 2>&1 | head -3
[[ ! -e "$lp" ]] && ok "this build is out of Applications" || bad "this build is out of Applications"
ls -A "$kept"
perl -e 'alarm shift; exec @ARGV' 40 open "$official"
for _ in $(seq 1 40); do lsof -t "$HOME/.t3/userdata/statev2.sqlite" >/dev/null 2>&1 && break; sleep 1; done
lsof -t "$HOME/.t3/userdata/statev2.sqlite" >/dev/null 2>&1 && ok "the old one opens on the data that came back" || bad "the old one opens"
pkill -f "T3 Code \(Beta\)"
sleep 4

echo; echo "=== The same undo, with the zip under the Finder's other name"
bash "$here/install.sh" >/dev/null || bad "a second install"
for zip in "$kept"/*.zip; do
  case "$zip" in *.app.zip) other="$kept/T3 Code (Beta).zip" ;; *) other="$kept/T3 Code (Beta).app.zip" ;; esac
  mv "$zip" "$other"
done
ls -A "$kept"
mv "$official" "$RUNNER_TEMP/first-undo.app"
bash "$here/install.sh" --undo
[[ -d "$official" ]] && codesign --verify --deep "$official" && ok "the old one is back under the other name too" || bad "the other name"

echo; echo "=== Undo once more"
bash "$here/install.sh" --undo && bad "a second undo should stop" || ok "a second undo stops"
echo; echo "$failures failed"
exit $((failures > 0))
