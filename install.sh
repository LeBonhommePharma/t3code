#!/bin/bash
# Leaves one T3 Code on LP's Mac: LP's own build, named T3 Code (Beta), installed by Homebrew.
# Threads and settings stay where they are, with a copy made first. Erases nothing of LP's: every
# other T3 Code app in Applications is zipped, the zip is checked, and the app goes to the Trash,
# and so do the apps that earlier lines set aside in ~/t3code-lp.
#
#   install.sh          one T3 Code, through Homebrew
#   install.sh --undo   take that one out and put back what it replaced
set -uo pipefail

REPO="LeBonhommePharma/t3code"
TAP="lebonhommepharma/t3code"
TAP_URL="${T3LP_TAP_URL:-https://github.com/$REPO}"
TAP_BRANCH="homebrew"
TOKEN="t3code-beta"
CASK="$TAP/$TOKEN"
APP_NAME="T3 Code (Beta).app"
APP_ID="com.t3tools.t3code"
OFFICIAL_TOKENS="t3-code t3-code@nightly"

APPS="/Applications"
T3_DATA="$HOME/.t3/userdata"
APP_PROFILE="$HOME/Library/Application Support/t3code-v2"
KEEP="$HOME/t3code-lp"
STAMP="$(date +%Y%m%dT%H%M%S)"
while [[ -e "$KEEP/before-homebrew-$STAMP" ]]; do sleep 1; STAMP="$(date +%Y%m%dT%H%M%S)"; done
LATEST="$KEEP/before-homebrew" # the run that --undo takes back

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_INSTALL_CLEANUP=1

say() { printf '%s\n' "$*"; }
stop() {
  printf 'STOPPED: %s\n' "$*" >&2
  exit 1
}

find_brew() {
  local place
  for place in "$(command -v brew 2>/dev/null)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
    [[ -n "$place" && -x "$place" ]] && { printf '%s' "$place"; return 0; }
  done
  return 1
}

# Whoever holds the database open is the one to quit, whatever its name: an app, a background
# service, or a server that a phone or another computer started.
check_closed() {
  local pids names
  pids="$( (lsof -t -- "$T3_DATA"/statev2.sqlite "$T3_DATA"/server-owner.sqlite 2>/dev/null || true) | sort -u | tr '\n' ' ')"
  # The app's own windows can outlive its server for a moment.
  pids="$pids $(pgrep -f '/T3 Code[^/]*\.app/Contents/MacOS/' | tr '\n' ' ' || true)"
  pids="$(printf '%s' "$pids" | tr -s ' ' | sed 's/^ //; s/ $//')"
  [[ -z "$pids" ]] && return 0
  if launchctl print "gui/$(id -u)/com.t3tools.t3code.service" >/dev/null 2>&1; then
    stop "T3 Code's background service is running. Nothing was changed. Tell Claude: the background service is on."
  fi
  names="$(ps -o comm= -p "$(printf '%s' "$pids" | tr ' ' ',')" 2>/dev/null | sed 's|.*/||' | sort -u | head -3 | paste -sd, - || true)"
  stop "T3 Code is still open${names:+ ($names)}. Quit it with Command Q, then run the same line again. Nothing was changed."
}

# A copy counts only once it reads the same as the original.
copy_folder() {
  local from="$1" to="$2" want got file
  mkdir -p "$(dirname "$to")"
  # -c clones on the Mac's own disk: instant, and no extra space until something changes.
  cp -Rpc "$from" "$to" 2>/dev/null || { rm -rf "$to"; cp -Rp "$from" "$to"; } || return 1
  want="$(cd "$from" && find . -type f | wc -l | tr -d ' ')"
  got="$(cd "$to" && find . -type f | wc -l | tr -d ' ')"
  [[ "$want" == "$got" ]] || return 1
  for file in "$from"/*.sqlite "$from"/*.sqlite-wal "$from"/*.json; do
    [[ -f "$file" ]] || continue
    cmp -s "$file" "$to/${file##*/}" || return 1
  done
}

app_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null; }
app_version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null; }
# How far the data's own structure has moved on; an app refuses data from a newer one.
data_step() { sqlite3 -readonly "$1/statev2.sqlite" 'select max(migration_id) from effect_sql_migrations' 2>/dev/null; }

# Read whole before looking: with pipefail, a grep that stops early would read as "no such command".
brew_has() {
  local all
  all="$("$BREW" commands 2>/dev/null)"
  [[ $'\n'"$all"$'\n' == *$'\n'"$1"$'\n'* ]]
}

installed_version() { "$BREW" list --cask --versions "$TOKEN" 2>/dev/null | awk '{print $2}'; }

# LP's build, whole, where Homebrew put it. Homebrew's record alone doesn't tell: the app can have been
# moved out, or another one dragged over it.
mine_is_there() {
  local version
  version="$(installed_version)"
  [[ -n "$version" && "$(app_version "$APPS/$APP_NAME")" == "$version" ]] &&
    codesign --verify --deep --strict "$APPS/$APP_NAME" 2>/dev/null
}

# Every T3 Code app in Applications, except that one.
other_apps() {
  local app mine=""
  mine_is_there && mine="$APPS/$APP_NAME"
  for app in "$APPS"/*.app; do
    [[ -d "$app" && ! -L "$app" && "$app" != "$mine" ]] || continue
    [[ "$(app_id "$app")" == "$APP_ID" ]] && printf '%s\n' "$app"
  done
  return 0
}

# Apps that earlier lines set aside. They carry the same identity as the one in Applications, so
# macOS can open either.
spare_apps() {
  local app
  [[ -d "$KEEP" ]] || return 0
  find "$KEEP" -type d -name '*.app' -prune -print 2>/dev/null | sort | while IFS= read -r app; do
    [[ "$(app_id "$app")" == "$APP_ID" ]] && printf '%s\n' "$app"
  done
  return 0
}

# Anywhere else, only named: a folder there can be one that iCloud or a project of LP's keeps.
elsewhere() {
  mdfind "kMDItemCFBundleIdentifier == '$APP_ID'" 2>/dev/null | while IFS= read -r app; do
    case "$app" in
      "$APPS"/* | "$KEEP"/* | "$HOME/.Trash"/* | /Volumes/* | "$CASKROOM"/*) ;;
      *) [[ -d "$app" ]] && printf '%s\n' "$app" ;;
    esac
  done
  return 0
}

official_records() {
  local token
  for token in $OFFICIAL_TOKENS; do
    [[ -d "$CASKROOM/$token" ]] && printf '%s\n' "$token"
  done
  return 0
}

to_trash() {
  local app="$1"
  if [[ -x /usr/bin/trash ]]; then /usr/bin/trash "$app" 2>/dev/null; fi
  [[ -e "$app" ]] || return 0
  # macOS can keep a terminal from moving another app. The Finder is always allowed to.
  osascript -e 'on run argv' -e 'tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)' -e 'end run' "$app" >/dev/null 2>&1
  [[ ! -e "$app" ]]
}

# The app as a zip that opens whole again.
zip_app() {
  local app="$1" zip="$2" look
  look="$(mktemp -d "${TMPDIR:-/tmp}/t3lp.XXXXXX")" || return 1
  ditto -c -k --sequesterRsrc --keepParent "$app" "$zip.making" &&
    ditto -x -k "$zip.making" "$look" &&
    codesign --verify --deep "$look/${app##*/}" 2>/dev/null &&
    mv "$zip.making" "$zip"
  local result=$?
  rm -rf "$look"
  return "$result"
}

unzip_app() {
  local zip="$1" name="$2" look result=1
  look="$(mktemp -d "${TMPDIR:-/tmp}/t3lp.XXXXXX")" || return 1
  if ditto -x -k "$zip" "$look" && codesign --verify --deep "$look/$name" 2>/dev/null && ditto "$look/$name" "$APPS/$name"; then
    result=0
  fi
  rm -rf "$look"
  return "$result"
}

# What a run took away, put back. Used when an install fails halfway and by --undo.
put_back() {
  local from="$1" zip name record ok=0
  for zip in "$from"/apps/*.app.zip; do
    [[ -f "$zip" ]] || continue
    name="$(basename "$zip" .zip)"
    [[ -d "$APPS/$name" ]] || unzip_app "$zip" "$name" || ok=1
  done
  for record in "$from"/homebrew/*; do
    [[ -d "$record" ]] || continue
    name="${record##*/}"
    [[ -d "$CASKROOM/$name" ]] || cp -Rp "$record" "$CASKROOM/$name" || ok=1
  done
  return "$ok"
}

add_tap() {
  local dir remote
  dir="$("$BREW" --repository)/Library/Taps/${TAP%%/*}/homebrew-${TAP##*/}"
  if [[ -d "$dir/.git" ]]; then
    remote="$(git -C "$dir" config remote.origin.url)"
    [[ "${remote%.git}" == "${TAP_URL%.git}" ]] || return 1
    git -C "$dir" pull -q --ff-only origin "$TAP_BRANCH" >/dev/null 2>&1 || return 1
  else
    mkdir -p "$(dirname "$dir")" || return 1
    git clone -q --single-branch --branch "$TAP_BRANCH" "$TAP_URL" "$dir" 2>/dev/null || return 1
  fi
  # The recipe lives on its own small branch. Homebrew follows whatever this names.
  git -C "$dir" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$TAP_BRANCH" || return 1
  [[ -f "$dir/Casks/$TOKEN.rb" ]] || return 1
  # Homebrew runs no recipe from outside its own catalogue until it is trusted. Only this one is.
  if brew_has trust; then "$BREW" trust --cask "$CASK" >/dev/null 2>&1 || return 1; fi
}

check_result() { mine_is_there && [[ -z "$(other_apps)" && -z "$(official_records)" ]]; }

# After the new app is in, so that a failed install leaves these where they were.
put_spares_away() {
  local app
  while IFS= read -r app; do
    [[ -n "$app" ]] || continue
    say "Putting a set-aside copy in the Trash: ${app#"$HOME/"}"
    to_trash "$app" || return 1
    rmdir "$(dirname "$app")" 2>/dev/null
  done <<<"$(spare_apps)"
  [[ -z "$(spare_apps)" ]]
}

brew_install() {
  mine_is_there && return 0
  # A record without its app: Homebrew would call it installed and do nothing.
  if [[ -n "$(installed_version)" ]]; then "$BREW" uninstall --cask --force "$CASK" || return 1; fi
  "$BREW" install --cask "$CASK"
}

install_one() {
  local work log others app token had
  had="$(installed_version)"
  if check_result && [[ -z "$(spare_apps)" ]]; then
    say "DONE: T3 Code (Beta) $(installed_version) is already your only T3 Code, and Homebrew has it as yours. Nothing was changed."
    return 0
  fi
  check_closed
  # Only someone who may write to the fork sees its drafts, and the app sits in one. Homebrew hands
  # no tokens of the shell on to its recipes, so gh has to manage without them here too.
  [[ "$(env -u GH_TOKEN -u GITHUB_TOKEN "$(command -v gh || echo "${BREW%/brew}/gh")" \
    api "repos/$REPO/releases?per_page=100" --jq 'any(.[]; .draft)' 2>/dev/null)" == true ]] ||
    stop "GitHub's gh command isn't signed in as the fork's owner. Nothing was changed. Sign in with: gh auth login"

  say "Getting your build..."
  log="$(mktemp "${TMPDIR:-/tmp}/t3lp-brew.XXXXXX")"
  add_tap || stop "Homebrew could not read your recipe from GitHub. Nothing was changed."
  if ! "$BREW" fetch --cask "$CASK" >"$log" 2>&1; then
    # An older Homebrew can't read the recipe.
    "$BREW" update >/dev/null 2>&1
    "$BREW" fetch --cask "$CASK" >"$log" 2>&1 || { tail -5 "$log" >&2; stop "the app could not be downloaded. Nothing was changed."; }
  fi

  say "Copying your T3 Code data..."
  work="$KEEP/before-homebrew-$STAMP"
  mkdir -p "$work/apps" "$work/homebrew"
  if [[ -d "$T3_DATA" ]]; then
    copy_folder "$T3_DATA" "$work/userdata" || stop "your data could not be copied. Nothing was changed."
  fi
  if [[ -d "$APP_PROFILE" ]]; then
    copy_folder "$APP_PROFILE" "$work/app-profile" || stop "the app's own settings could not be copied. Nothing was changed."
  fi

  others="$(other_apps)"
  while IFS= read -r app; do
    [[ -n "$app" ]] || continue
    say "Putting ${app##*/} away..."
    zip_app "$app" "$work/apps/${app##*/}.zip" || stop "${app##*/} could not be zipped, so it was left alone. Nothing was changed."
  done <<<"$others"
  while IFS= read -r app; do
    [[ -n "$app" ]] || continue
    if ! to_trash "$app"; then
      put_back "$work"
      stop "macOS would not let ${app##*/} be moved. Your data and your apps are as they were. Drag it to the Trash, then run the same line again."
    fi
  done <<<"$others"
  # Homebrew's note that it once installed the official app. With it gone, an upgrade has nothing to bring back.
  while IFS= read -r token; do
    [[ -n "$token" ]] || continue
    mv "$CASKROOM/$token" "$work/homebrew/$token" || { put_back "$work"; stop "Homebrew's record of $token could not be moved. Your data and your apps are as they were."; }
  done <<<"$(official_records)"

  say "Installing it with Homebrew..."
  if ! brew_install >"$log" 2>&1 || ! check_result; then
    tail -5 "$log" >&2
    "$BREW" uninstall --cask --force "$CASK" >/dev/null 2>&1
    put_back "$work" || stop "Homebrew could not install it, and something could not be put back. Everything is in $work."
    stop "Homebrew could not install it. Your data and your apps are as they were."
  fi
  # --undo goes back to before the first run, not to a later repair of it.
  [[ -n "$had" && -d "$LATEST" ]] || ln -sfn "$work" "$LATEST"

  put_spares_away || stop "T3 Code (Beta) is in, but a set-aside copy could not be moved: $(spare_apps | head -1). Drag it to the Trash."

  while IFS= read -r app; do
    [[ -n "$app" ]] && say "Left alone: another T3 Code sits in ${app/#"$HOME"/~}."
  done <<<"$(elsewhere)"
  "$BREW" list --cask t3-code-cli >/dev/null 2>&1 &&
    say "Left alone: Homebrew also has T3 Code's own t3 command (t3-code-cli), which can't open your newer data."
  say 'The first time it opens, macOS asks about "t3code Safe Storage": type your Mac password and choose Always Allow.'
  say "DONE: T3 Code (Beta) $(installed_version) is your only T3 Code, and Homebrew has it as yours. Your data is copied to $work."
}

undo() {
  local from now aside
  [[ -L "$LATEST" && -d "$LATEST" ]] || stop "there is nothing to take back. Nothing was changed."
  check_closed
  from="$(cd "$LATEST" && pwd -P)"
  aside="$KEEP/undone-homebrew-$STAMP"
  if [[ -n "$(installed_version)" ]]; then
    "$BREW" uninstall --cask "$CASK" >/dev/null 2>&1 || stop "Homebrew could not take the app out. Nothing was changed."
  fi
  put_back "$from" || stop "something could not be put back. Everything is in $from."
  # The data goes back only if the newer app has changed its structure: otherwise the app that
  # comes back can read it, and what was written since stays.
  now="$(data_step "$T3_DATA")"
  if [[ -d "$from/userdata" && "$now" != "$(data_step "$from/userdata")" ]]; then
    mkdir -p "$aside"
    copy_folder "$from/userdata" "$T3_DATA.restoring-$STAMP" || stop "the copy of your data could not be read back. Your data is as it was."
    mv "$T3_DATA" "$aside/userdata" && mv "$T3_DATA.restoring-$STAMP" "$T3_DATA"
    say "Your data is back as it was before. What was written since is kept in $aside."
  fi
  if brew_has untrust; then "$BREW" untrust --cask "$CASK" >/dev/null 2>&1; fi
  "$BREW" untap "$TAP" >/dev/null 2>&1
  rm -f "$LATEST"
  say "UNDONE: the T3 Code apps are as they were before. The copies stay in $from."
}

BREW="$(find_brew)" || stop "Homebrew isn't on this Mac. Nothing was changed."
CASKROOM="$("$BREW" --caskroom)"
case "${1:-}" in
  "") install_one ;;
  --undo) undo ;;
  *) stop "only --undo is known here. Nothing was changed." ;;
esac
