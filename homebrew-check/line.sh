#!/bin/bash
# Runs LP's Homebrew line on a cloud Mac, in the states LP's Mac is or can be in.
# Usage: line.sh <LP build zip> <official zip>
#
# On an Intel Mac LP's app can't open. OPENS=no then stands in for an open app with processes that hold
# the same file or carry the same path, and for the new build with LP's present one under the new name.
set -uo pipefail
cd "$(dirname "$0")/.."
lp_zip="$1"
official_zip="$2"
line() { curl -fsSL "https://raw.githubusercontent.com/$GITHUB_REPOSITORY/$LINE_COMMIT/install.sh" | bash -s -- "$@"; }

OPENS="${OPENS:-yes}"
PART="${PART:-tonight official later}"
apps="/Applications"
beta="$apps/T3 Code (Beta).app"
lp="$apps/T3 Code (LP unofficial).app"
data="$HOME/.t3/userdata"
keep="$HOME/t3code-lp"
caskroom="$(brew --caskroom)"
out="${OUT:-$RUNNER_TEMP/shots}"
mkdir -p "$out"
failures=0

ok() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; failures=$((failures + 1)); }
title() { echo; echo "=== $(date +%H:%M:%S) $*"; }
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
exe() { printf '%s/Contents/MacOS/%s' "$1" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$1/Contents/Info.plist")"; }
step_of() { sqlite3 -readonly "$1/statev2.sqlite" 'select max(migration_id) from effect_sql_migrations' 2>&1; }
fingerprint() { (cd "$1" 2>/dev/null && find . -type f ! -name '*.sqlite-shm' -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-16); }
t3_apps() { ls -d "$apps"/T3\ Code*.app 2>/dev/null | sed 's|.*/||' | paste -sd'|' -; }
mine() { [[ "$(codesign -dv "$beta" 2>&1)" == *"Signature=adhoc"* ]]; }
# Names, versions and what is in the keep folder: what "nothing was changed" has to leave alone.
state() {
  t3_apps
  brew list --cask --versions 2>/dev/null | grep -i t3 | sort
  ls -1 "$keep" 2>/dev/null
  fingerprint "$data"
}
run() { # expected exit, expected words, label, args...
  local want="$1" words="$2" label="$3" said code
  shift 3
  said="$(line "$@" 2>&1)"
  code=$?
  printf '%s\n' "$said" | sed 's/^/      /'
  if [[ "$code" == "$want" && "$said" == *"$words"* ]]; then ok "$label"; else bad "$label (exit $code)"; fi
}
open_app() {
  if [[ "$OPENS" == yes ]]; then node scripts/open-app.ts --out "$out" "$@"; return; fi
  while (($#)); do
    if [[ "$1" == --hold ]]; then
      (exec -a "$beta/Contents/MacOS/T3 Code (Beta)" tail -f "$data/statev2.sqlite") >/dev/null 2>&1 &
      local pid="$!"
      echo "$pid" > "$2"
      while [[ -f "$2" ]]; do sleep 1; done
      kill "$pid" 2>/dev/null
    fi
    shift
  done
}
# LP's present build under the new name, as a stand-in for a build of the fork.
make_build() { # version, zip
  local dir="$RUNNER_TEMP/make-$1"
  ditto -x -k "$lp_zip" "$dir"
  mv "$dir/T3 Code (LP unofficial).app" "$dir/T3 Code (Beta).app"
  for key in CFBundleName CFBundleDisplayName; do
    /usr/libexec/PlistBuddy -c "Set :$key T3 Code (Beta)" "$dir/T3 Code (Beta).app/Contents/Info.plist"
  done
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $1" "$dir/T3 Code (Beta).app/Contents/Info.plist"
  codesign --force --sign - --preserve-metadata=entitlements,flags "$dir/T3 Code (Beta).app"
  ditto -c -k --sequesterRsrc --keepParent "$dir/T3 Code (Beta).app" "$2"
}
# Puts a zip in a draft of its own, as the fork's build does, and points the test's recipe at it.
offer() { # version, zip
  local asset
  asset="$(gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100" \
    --jq ".[] | select(.draft and .tag_name == \"$draft\") | .assets[] | select(.name == \"${2##*/}\") | .id")"
  change -e "s/^(  version )\"[^\"]*\"/\1\"$1\"/" \
    -e "s/^(  sha256 )\"[^\"]*\"/\1\"$(shasum -a 256 "$2" | cut -d' ' -f1)\"/" \
    -e "s/(asset: )\"[^\"]*\"/\1\"$asset\"/"
}
only_mine() {
  local label="$1"
  [[ "$(t3_apps)" == "T3 Code (Beta).app" ]] && ok "$label: one T3 Code in Applications" || bad "$label: one T3 Code in Applications, found $(t3_apps)"
  mine && codesign --verify --deep --strict "$beta" && ok "$label: it is LP's build, whole" || bad "$label: it is LP's build, whole"
  [[ "$(xattr -lr "$beta" 2>/dev/null | grep -c com.apple.quarantine)" == 0 ]] && ok "$label: macOS has no download mark to refuse" || bad "$label: download mark"
  brew list --cask --full-name 2>/dev/null | grep -qx "lebonhommepharma/t3code/t3code-beta" && ok "$label: Homebrew has it as LP's own" || { bad "$label: Homebrew has it as LP's own"; brew list --cask --full-name; }
  [[ -z "$(openable_in_keep)" ]] && ok "$label: no app left in t3code-lp" || { bad "$label: no app left in t3code-lp"; openable_in_keep; }
  [[ ! -d "$caskroom/t3-code" && ! -d "$caskroom/t3-code@nightly" ]] && ok "$label: no record of the official app" || bad "$label: no record of the official app"
}
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
by_identity() { limit 15 osascript -e 'POSIX path of (path to application id "com.t3tools.t3code")' 2>&1; }
openable_in_keep() { find "$keep" -type d -name '*.app' -prune 2>/dev/null; }
answer_keychain() {
  sleep 14
  screencapture -x "$out/$1-question.png"
  limit 20 osascript <<'SCRIPT' 2>&1 | head -3 | sed 's/^/      answer: /'
tell application "System Events" to tell process "SecurityAgent"
  set value of text field 1 of window 1 to "lp-check"
  delay 1
  click button "Always Allow" of window 1
end tell
SCRIPT
}

# gh signed in as on LP's Mac, in its own settings. Homebrew hands no token of the shell to a recipe.
mkdir -p "$HOME/.config/gh"
printf 'github.com:\n    oauth_token: %s\n    user: check\n    git_protocol: https\n' "$GH_TOKEN" > "$HOME/.config/gh/hosts.yml"
unset GH_TOKEN GITHUB_TOKEN

title "A recipe of the test's own, with two builds to offer"
draft="check-$GITHUB_RUN_ID-${PART// /}-$(uname -m)-$(sw_vers -productVersion)"
new1="0.1.18-pr.5.9001"
new2="0.1.18-pr.5.9002"
make_build "$new1" "$RUNNER_TEMP/T3-Code-$new1.zip"
make_build "$new2" "$RUNNER_TEMP/T3-Code-$new2.zip"
gh release create "$draft" "$RUNNER_TEMP/T3-Code-$new1.zip" "$RUNNER_TEMP/T3-Code-$new2.zip" -R "$GITHUB_REPOSITORY" \
  --draft --title "Files of a running check" --notes "Made by a check of the Homebrew line, which removes it at its end."
drop_draft() {
  gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq ".[] | select(.draft and .tag_name == \"$draft\") | .id" |
    while read -r id; do gh api -X DELETE "repos/$GITHUB_REPOSITORY/releases/$id"; done
}
trap drop_draft EXIT
git clone -q --bare --single-branch --branch homebrew "https://github.com/$GITHUB_REPOSITORY" "$RUNNER_TEMP/remote.git"
git clone -q "$RUNNER_TEMP/remote.git" "$RUNNER_TEMP/edit"
git -C "$RUNNER_TEMP/edit" config user.name check
git -C "$RUNNER_TEMP/edit" config user.email check@example.invalid
change() { (cd "$RUNNER_TEMP/edit" && sed -i '' -E "$@" Casks/t3code-beta.rb && git commit -qam change && git push -q origin homebrew); }
own_recipe() { export T3LP_TAP_URL="file://$RUNNER_TEMP/remote.git"; }
if [[ "$OPENS" != yes ]]; then
  change '/^  depends_on arch:/d'
  offer "$new1" "$RUNNER_TEMP/T3-Code-$new1.zip"
  own_recipe
fi

if [[ "$OPENS" == yes ]]; then
keychain="$RUNNER_TEMP/lp-check.keychain-db"
security create-keychain -p lp-check "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p lp-check "$keychain"
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"
fi

title "As on LP's Mac tonight: LP's build in Applications and a second copy set aside, the old app in the Trash, its zip kept"
mkdir -p "$data" "$keep"/{official-app,app-20270101T194510,copy-20270101T194510/userdata,before-lp-build/userdata} "$HOME/.Trash"
cp scripts/fixtures/desktop-launch/statev2.sqlite "$data/statev2.sqlite"
ditto -x -k "$lp_zip" "$apps"
ditto -x -k "$official_zip" "$HOME/.Trash"
ditto -x -k "$lp_zip" "$keep/app-20270101T194510"
cp "$official_zip" "$keep/official-app/T3 Code (Beta).zip"
for app in "$lp" "$keep/app-20270101T194510/T3 Code (LP unofficial).app" "$HOME/.Trash/T3 Code (Beta).app"; do "$lsregister" -f "$app"; done
open_app --executable "$(exe "$lp")" --name 1-lp-unofficial --switch on && ok "LP's present build opens" || bad "LP's present build opens"
echo "macOS answers for the identity with: $(by_identity)"
before_step="$(step_of "$data")"
echo "data is at step $before_step; apps: $(t3_apps)"

hold="$RUNNER_TEMP/hold"
if [[ "$PART" == *tonight* ]]; then
title "While T3 Code is open"
open_app --executable "$(exe "$lp")" --name 2-open --hold "$hold" >/dev/null 2>&1 &
opener=$!
for _ in $(seq 1 60); do [[ -f "$hold" ]] && break; sleep 1; done
run 1 "STOPPED: T3 Code is still open" "stops while it is open"
[[ "$(t3_apps)" == "T3 Code (LP unofficial).app" && -n "$(openable_in_keep)" && -z "$(ls -d "$keep"/before-homebrew* 2>/dev/null)" ]] && ok "nothing was changed" || bad "nothing was changed"
rm -f "$hold"
wait "$opener"
sleep 2

title "GitHub's command not signed in"
was="$(state)"
(unset GH_TOKEN GITHUB_TOKEN; export GH_CONFIG_DIR="$RUNNER_TEMP/nobody"; run 1 "STOPPED: GitHub's gh command isn't signed in" "stops without a sign-in"; exit "$failures") || failures=$((failures + 1))
[[ "$(state)" == "$was" ]] && ok "nothing was changed" || bad "nothing was changed"

title "The line, in LP's present state"
before="$(fingerprint "$data")"
run 0 "is your only T3 Code, and Homebrew has it as yours" "the line"
only_mine "after the line"
[[ "$(fingerprint "$data")" == "$before" ]] && ok "the data is untouched" || bad "the data is untouched"
[[ "$(fingerprint "$keep/before-homebrew/userdata")" == "$before" ]] && ok "the copy is identical" || bad "the copy is identical"
ls -1 "$keep" "$keep/before-homebrew/apps" | sed 's/^/      /'
ls -1 "$HOME/.Trash" 2>&1 | sed 's/^/      Trash: /'
who="$(by_identity)"; [[ "${who%/}" == "$beta" ]] && ok "macOS goes to it by identity" || bad "macOS goes to it by identity: $who"

title "The same line again"
was="$(state)"
run 0 "Nothing was changed" "the same line again"
[[ "$(state)" == "$was" ]] && ok "and nothing did change" || { bad "and nothing did change"; diff <(echo "$was") <(state); }

if [[ "$OPENS" == yes ]]; then
title "It opens on the same data, after macOS's one question"
open_app --executable "$(exe "$beta")" --name 3-beta --expect-switch true > "$RUNNER_TEMP/first.txt" 2>&1 &
opener=$!
answer_keychain 3-beta
wait "$opener" && ok "it opens, shows the thread and has the switch" || bad "it opens, shows the thread and has the switch"
cat "$RUNNER_TEMP/first.txt"
grep -q "it reads true" "$RUNNER_TEMP/first.txt" && ok "the switch LP turned on is still on" || bad "the switch LP turned on is still on"
echo "data is at step $(step_of "$data")"

title "A plain open, as a double click does"
limit 40 open "$beta"
echo "      open answered $?"
for _ in $(seq 1 25); do [[ -n "$(limit 10 lsof -t "$data/statev2.sqlite" 2>/dev/null)" ]] && break; sleep 1; done
sleep 4
screencapture -x "$out/4-double-click.png"
[[ -n "$(limit 10 lsof -t "$data/statev2.sqlite" 2>/dev/null)" ]] && ok "it opens and stays open" || bad "it opens and stays open"
run 0 "Nothing was changed" "the line while the right app is open"
pkill -TERM -f "/T3 Code \\(Beta\\)\\.app/Contents/MacOS/"; sleep 6
fi

title "Homebrew's own upgrades, and the official app asked for by mistake"
brew upgrade 2>&1 | grep -i "t3" | sed 's/^/      /'
brew upgrade --cask --greedy 2>&1 | grep -i "t3" | sed 's/^/      /'
only_mine "after brew upgrade --greedy"
brew install --cask t3-code 2>&1 | tail -4 | sed 's/^/      /'
mine && [[ "$(t3_apps)" == "T3 Code (Beta).app" ]] && ok "installing the official one is refused" || bad "installing the official one is refused"

title "Undo"
run 0 "UNDONE" "undo" --undo
[[ "$(t3_apps)" == "T3 Code (LP unofficial).app" ]] && codesign --verify --deep --strict "$lp" && ok "the former app is back, whole" || bad "the former app is back: $(t3_apps)"
brew list --cask 2>/dev/null | grep -q t3code-beta && bad "Homebrew let go of it" || ok "Homebrew let go of it"
[[ "$(step_of "$data")" == "$before_step" ]] && ok "the data suits the app that came back" || bad "the data suits the app that came back"
run 1 "there is nothing to take back" "undo twice" --undo
fi

if [[ "$PART" == *official* ]]; then
title "With Homebrew's record of the official app, and that app in the Trash"
brew install --cask t3-code 2>&1 | tail -2 | sed 's/^/      /'
mkdir -p "$RUNNER_TEMP/trashed" && mv "$beta" "$RUNNER_TEMP/trashed/"
run 0 "is your only T3 Code, and Homebrew has it as yours" "the line with an official record"
only_mine "official record"
ls -d "$keep"/before-homebrew/homebrew/* | sed 's/^/      /'
brew upgrade --cask --greedy 2>&1 | grep -i "t3" | sed 's/^/      /'
only_mine "official record, after brew upgrade --greedy"
run 0 "UNDONE" "undo with an official record" --undo
[[ -d "$caskroom/t3-code" && "$(t3_apps)" == "T3 Code (LP unofficial).app" ]] && ok "the record and the former app are back" || bad "the record and the former app are back: $(t3_apps)"

title "With the official app in Applications too, from Homebrew"
ditto "$RUNNER_TEMP/trashed/T3 Code (Beta).app" "$beta"
run 0 "is your only T3 Code, and Homebrew has it as yours" "the line with both apps there"
only_mine "both apps"
run 0 "UNDONE" "undo with both apps" --undo
[[ "$(t3_apps)" == "T3 Code (Beta).app|T3 Code (LP unofficial).app" ]] && ! mine && codesign --verify --deep --strict "$beta" && ok "both are back, whole" || bad "both are back: $(t3_apps)"
fi

if [[ "$PART" == *later* ]]; then
title "Homebrew fails halfway"
change 's/^  app "T3 Code \(Beta\)\.app"/  app "Not there.app"/'
own_recipe
was="$(t3_apps) $(fingerprint "$data") $(ls "$caskroom" | grep t3 | paste -sd, -)"
run 1 "Your data and your apps are as they were" "stops and puts everything back"
[[ "$(t3_apps) $(fingerprint "$data") $(ls "$caskroom" | grep t3 | paste -sd, -)" == "$was" ]] && ok "everything is back" || bad "everything is back: $(t3_apps)"
change 's/^  app "Not there\.app"/  app "T3 Code (Beta).app"/'

title "A later version of the fork"
run 0 "is your only T3 Code, and Homebrew has it as yours" "the line after the failure"
version="$(brew list --cask --versions t3code-beta | awk '{print $2}')"
offer "$new2" "$RUNNER_TEMP/T3-Code-$new2.zip"
unset HOMEBREW_NO_AUTO_UPDATE
brew update 2>&1 | tail -4 | sed 's/^/      /'
brew outdated --cask 2>/dev/null | grep t3 | sed 's/^/      outdated: /'
open_app --executable "$(exe "$beta")" --name 5-open-upgrade --hold "$hold" >/dev/null 2>&1 &
opener=$!
for _ in $(seq 1 90); do [[ -f "$hold" ]] && break; sleep 1; done
said="$(brew upgrade t3code-beta 2>&1)"; code=$?
printf '%s\n' "$said" | tail -8 | sed 's/^/      /'
[[ "$code" != 0 && "$said" == *"T3 Code is open"* && "$(brew list --cask --versions t3code-beta | awk '{print $2}')" == "$version" ]] && kill -0 "$(cat "$hold")" && mine && ok "an upgrade waits while it is open, and it goes on running" || bad "an upgrade waits while it is open (exit $code)"
rm -f "$hold"; wait "$opener"; sleep 3
brew upgrade t3code-beta 2>&1 | tail -6 | sed 's/^/      /'
now="$(brew list --cask --versions t3code-beta | awk '{print $2}')"
[[ "$version" != "$now" && "$now" == "$new2" ]] && ok "brew upgrade moved it from $version to $now" || bad "brew upgrade moved it from $version to $now"
[[ "$(t3_apps)" == "T3 Code (Beta).app" ]] && mine && ok "still one app, LP's build" || bad "still one app, LP's build: $(t3_apps)"
run 0 "Nothing was changed" "the line after an upgrade"
fi

echo
echo "failures: $failures"
exit $((failures > 0))
