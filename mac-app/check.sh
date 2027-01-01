#!/bin/bash
# Runs the installer and the app on a cloud Mac in the states its owner's Mac can be in.
# Usage: check.sh <official.zip> <installer command...>
set -uo pipefail
official_zip="$1"
shift
install=("$@")

official="/Applications/T3 Code (Beta).app"
lp="/Applications/T3 Code (LP unofficial).app"
data="$HOME/.t3/userdata"
profile="$HOME/Library/Application Support/t3code-v2"
out="${OUT:-$RUNNER_TEMP/shots}"
mkdir -p "$out"
failures=0

ok() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; failures=$((failures + 1)); }
title() { echo; echo "=== $*"; }
exe() { printf '%s/Contents/MacOS/%s' "$1" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist")"; }
head_of() { sqlite3 -readonly "$1/statev2.sqlite" 'select max(migration_id) from effect_sql_migrations' 2>&1; }
fingerprint() { (cd "$1" 2>/dev/null && find . -type f ! -name '*.sqlite-shm' -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-16); }
run_install() { # expected exit, expected words, label, args...
  local want_code="$1" words="$2" label="$3"
  shift 3
  local said code
  said="$("${install[@]}" "$@" 2>&1)"
  code=$?
  printf '%s\n' "$said" | sed 's/^/      /'
  if [[ "$code" == "$want_code" && "$said" == *"$words"* ]]; then ok "$label"; else bad "$label (exit $code)"; fi
}
open_app() { node "$(dirname "$0")/open-app.ts" --out "$out" "$@"; }

# A keychain with a known password stands in for the login one, whose password is not ours to know.
keychain="$RUNNER_TEMP/lp-check.keychain-db"
security create-keychain -p lp-check "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p lp-check "$keychain"
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }

title "The stable app first, on its own data, as on LP's Mac"
mkdir -p "$data"
cp scripts/fixtures/desktop-launch/statev2.sqlite "$data/statev2.sqlite"
ditto -x -k "$official_zip" /Applications
codesign -dv "$official" 2>&1 | grep -E "^(Identifier|TeamIdentifier|Authority)" | head -3
open_app --executable "$(exe "$official")" --name 1-stable --expect-switch false && ok "stable app opens" || bad "stable app opens"
echo "data is at step $(head_of "$data")"
before_head="$(head_of "$data")"
security dump-keychain 2>/dev/null | grep -E '"(svce|acct)"<blob>=.*(T3|t3)' | sort -u

title "Installing while T3 Code is open changes nothing"
hold="$RUNNER_TEMP/hold"
open_app --executable "$(exe "$official")" --name 2-stable-open --hold "$hold" >/dev/null 2>&1 &
opener=$!
for _ in $(seq 1 60); do [[ -f "$hold" ]] && break; sleep 1; done
run_install 1 "STOPPED: T3 Code is still open" "stops while the app is open"
[[ ! -e "$lp" && ! -e "$HOME/t3code-lp" ]] && ok "nothing was written" || bad "nothing was written"
rm -f "$hold"
wait "$opener"
sleep 2

title "First install"
before="$(fingerprint "$data")"
run_install 0 "DONE: T3 Code (LP unofficial) is in Applications" "first install"
[[ "$(fingerprint "$data")" == "$before" ]] && ok "the live data is untouched" || bad "the live data is untouched"
[[ "$(fingerprint "$HOME/t3code-lp/before-lp-build/userdata")" == "$before" ]] && ok "the copy is identical" || bad "the copy is identical"
[[ -d "$official" ]] && ok "the official app is still there" || bad "the official app is still there"
xattr -lr "$lp" 2>/dev/null | grep -c com.apple.quarantine | sed 's/^/files marked as downloaded: /'
spctl -a -vv "$lp" 2>&1 | head -3 | sed 's/^/      Gatekeeper: /'

# The rest installs from the file a browser would leave, so each round doesn't fetch 500 MB again.
kept=("${install[@]}")
mkdir -p "$HOME/Downloads"
(cd "$RUNNER_TEMP/built" && zip -q -0 "$HOME/Downloads/t3code-lp-mac.zip" ./*.zip)
xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;" "$HOME/Downloads/t3code-lp-mac.zip"
install=(env PATH=/usr/bin:/bin:/usr/sbin:/sbin "${kept[@]}")

title "LP's build on the same data: macOS asks once about T3 Code's own key"
open_app --executable "$(exe "$lp")" --name 3-lp --expect-switch true --switch on > "$RUNNER_TEMP/first.txt" 2>&1 &
opener=$!
sleep 14
screencapture -x "$out/3-lp-question-screen.png"
limit 20 osascript <<'SCRIPT' 2>&1 | head -5 | cut -c1-1500 | sed 's/^/      question: /'
tell application "System Events" to tell process "SecurityAgent"
  set words to value of every static text of window 1
  set names to name of every button of window 1
  return (words & {"| buttons:"} & names) as text
end tell
SCRIPT
limit 20 osascript <<'SCRIPT' 2>&1 | head -5 | sed 's/^/      answer: /'
tell application "System Events" to tell process "SecurityAgent"
  set value of text field 1 of window 1 to "lp-check"
  delay 1
  click button "Always Allow" of window 1
end tell
SCRIPT
if wait "$opener"; then
  cat "$RUNNER_TEMP/first.txt"
  ok "LP's build opens on the same data, with the switch, once allowed"
else
  cat "$RUNNER_TEMP/first.txt"
  bad "allowed by hand on the question"
  echo "Falling back to a key both apps may read, which is what Always Allow leaves behind."
  security delete-generic-password -s "t3code Safe Storage" "$keychain" >/dev/null
  security add-generic-password -A -a "t3code Key" -s "t3code Safe Storage" -w "$(openssl rand -base64 16)" "$keychain"
  cdhash="$(codesign -dvvv "$lp" 2>&1 | sed -n 's/^CDHash=//p')"
  security set-generic-password-partition-list -S "teamid:ARK85ZXQ4Z,cdhash:$cdhash,unsigned:,apple-tool:" \
    -s "t3code Safe Storage" -k lp-check "$keychain" >/dev/null
  open_app --executable "$(exe "$lp")" --name 3-lp-allowed --expect-switch true --switch on && ok "LP's build opens on the same data, with the switch" || bad "LP's build opens on the same data, with the switch"
fi
echo "data is at step $(head_of "$data")"
grep -o '"switchLimitedThreads":[a-z ]*' "$data/settings.json" | head -1 | grep -q true && ok "the setting is saved" || { bad "the setting is saved"; head -c 600 "$data/settings.json"; }
security dump-keychain 2>/dev/null | grep -E '"(svce|acct)"<blob>=.*(T3|t3)' | sort -u
open_app --executable "$(exe "$lp")" --name 4-lp-again --expect-switch true | tee "$RUNNER_TEMP/again.txt"
grep -q "it reads true" "$RUNNER_TEMP/again.txt" && ok "still on after quitting and opening again" || bad "still on after quitting and opening again"

title "The stable app after LP's build (told to LP, not required to work)"
open_app --executable "$(exe "$official")" --name 5-stable-after

title "Same line again"
run_install 0 "DONE: T3 Code (LP unofficial) is in Applications" "second install"
[[ "$(fingerprint "$HOME/t3code-lp/before-lp-build/userdata")" == "$before" ]] && ok "the first copy is still the original" || bad "the first copy is still the original"

title "Undo"
run_install 0 "UNDONE: T3 Code is as it was" "undo" --undo
[[ "$(fingerprint "$data")" == "$before" && "$(head_of "$data")" == "$before_head" ]] && ok "the data is back as it was" || bad "the data is back as it was"
[[ ! -e "$lp" ]] && ok "LP's build is out of Applications" || bad "LP's build is out of Applications"
open_app --executable "$(exe "$official")" --name 6-stable-after-undo --expect-switch false && ok "the stable app opens after the undo" || bad "the stable app opens after the undo"
run_install 1 "there is no copy to put back" "undo twice says so" --undo

app_runs() { pgrep -f "/T3 Code \\(LP unofficial\\)\\.app/Contents/MacOS/" >/dev/null; }
quit_lp() {
  pkill -TERM -f "/T3 Code \\(LP unofficial\\)\\.app/Contents/MacOS/" || true
  for _ in $(seq 1 15); do app_runs || break; sleep 1; done
}
double_click() { # picture name
  limit 30 open "$lp"
  echo "      open answered $?"
  for _ in $(seq 1 15); do [[ -n "$(limit 10 lsof -t "$data/statev2.sqlite" 2>/dev/null)" ]] && break; sleep 1; done
  sleep 5
  limit 15 screencapture -x "$out/$1-screen.png"
}

title "From a browser's download, marked as one"
run_install 0 "DONE: T3 Code (LP unofficial) is in Applications" "install from a browser's download"
xattr -lr "$lp" 2>/dev/null | grep -c com.apple.quarantine | sed 's/^/files marked as downloaded: /'
double_click 7-browser-double-click
app_runs && echo "      it runs" || echo "      macOS holds it back"
quit_lp
limit 10 osascript -e 'tell application "System Events" to tell process "CoreServicesUIAgent" to click button 1 of window 1' 2>&1 | head -2
mkdir -p "$RUNNER_TEMP/away" && mv "$HOME/Downloads/t3code-lp-mac.zip" "$RUNNER_TEMP/away/"

title "Fetched by GitHub's tool, then a double click"
install=("${kept[@]}")
run_install 0 "DONE: T3 Code (LP unofficial) is in Applications" "install through GitHub's tool again"
xattr -lr "$lp" 2>/dev/null | grep -c com.apple.quarantine | sed 's/^/files marked as downloaded: /'
double_click 8-double-click
app_runs && ok "a double click opens it and it stays open" || bad "a double click opens it and it stays open"
run_install 1 "STOPPED: T3 Code is still open" "stops while LP's build is open"
quit_lp
install=(env PATH=/usr/bin:/bin:/usr/sbin:/sbin "${kept[@]}")

title "Without GitHub's tool: nothing downloaded, or a cut download"
run_install 1 "STOPPED: the app isn't here yet" "says where to get it"
head -c 3000000 "$RUNNER_TEMP"/built/*.zip > "$HOME/Downloads/$ZIP_NAME"
run_install 1 "STOPPED: the app isn't here yet" "a cut download is refused"
mv "$HOME/Downloads/$ZIP_NAME" "$RUNNER_TEMP/away/"

echo
ls -1 "$HOME/t3code-lp"
echo "failures: $failures"
exit $((failures > 0))
