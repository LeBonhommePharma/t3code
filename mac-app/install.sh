#!/bin/bash
# Puts LP's unofficial build of T3 Code in Applications, beside the official app, after copying the
# data both apps share. Opens nothing, deletes nothing. "--undo" puts everything back.
#
#   install.sh          copy the data, install the app
#   install.sh --undo   put the data and Applications back as they were before the first install
set -euo pipefail

REPO="LeBonhommePharma/t3code"
RUN_ID="${T3LP_RUN_ID:-53187947061}"
ARTIFACT="${T3LP_ARTIFACT:-t3code-lp-mac}"
ZIP_NAME="${T3LP_ZIP_NAME:-T3-Code-0.1.18-pr.4.1-arm64.zip}"
ZIP_SHA256="${T3LP_ZIP_SHA256:-73d8ccca29dab69166dbc684a4bb976fb069fb41ea314f818e8ae50d23e07a44}"
APP_NAME="T3 Code (LP unofficial).app"

APPS="/Applications"
T3_DATA="$HOME/.t3/userdata"
APP_PROFILE="$HOME/Library/Application Support/t3code-v2"
KEEP="$HOME/t3code-lp"
ORIGINAL="$KEEP/before-lp-build"
# The official app, once taken out of Applications, as a zip: both apps have the same identifier,
# and macOS starts an app from any folder and under any name, so only a zip is sure not to open.
OFFICIAL_KEPT="$KEEP/official-app"
STAMP="$(date +%Y%m%dT%H%M%S)"

say() { printf '%s\n' "$*"; }
stop() {
  printf 'STOPPED: %s\n' "$*" >&2
  exit 1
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
  local from="$1" to="$2"
  mkdir -p "$(dirname "$to")"
  # -c clones on the Mac's own disk: instant, and no extra space until something changes.
  cp -Rpc "$from" "$to" 2>/dev/null || { rm -rf "$to"; cp -Rp "$from" "$to"; }
  local want got
  want="$(cd "$from" && find . -type f | wc -l | tr -d ' ')"
  got="$(cd "$to" && find . -type f | wc -l | tr -d ' ')"
  [[ "$want" == "$got" ]] || return 1
  local file
  for file in "$from"/*.sqlite "$from"/*.sqlite-wal "$from"/*.json; do
    [[ -f "$file" ]] || continue
    cmp -s "$file" "$to/${file##*/}" || return 1
  done
}

find_zip() {
  local dir="$1" found
  found="$(find "$dir" -maxdepth 3 -type f -name "$ZIP_NAME" 2>/dev/null | head -1)"
  [[ -n "$found" ]] && printf '%s' "$found"
}

matches() { [[ "$(shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1)" == "$ZIP_SHA256" ]]; }

# GitHub's own tool when it is here and signed in, otherwise the copy a browser downloaded.
get_zip() {
  local work="$1" outer zip
  if command -v gh >/dev/null 2>&1 && gh run download "$RUN_ID" -R "$REPO" -n "$ARTIFACT" -D "$work/download" </dev/null >/dev/null 2>&1; then
    zip="$(find_zip "$work/download" || true)"
    if [[ -n "$zip" ]] && matches "$zip"; then
      printf '%s' "$zip"
      return 0
    fi
  fi
  local place
  for place in "$HOME/Downloads" /Volumes/*/; do
    [[ -L "${place%/}" ]] && continue # the Mac's own disk again
    zip="$(find_zip "$place" || true)"
    if [[ -n "$zip" ]] && matches "$zip"; then
      printf '%s' "$zip"
      return 0
    fi
    while IFS= read -r outer; do
      rm -rf "$work/outer"
      ditto -x -k "$outer" "$work/outer" 2>/dev/null || continue
      zip="$(find_zip "$work/outer" || true)"
      if [[ -n "$zip" ]] && matches "$zip"; then
        printf '%s' "$zip"
        return 0
      fi
    done < <(find "$place" -maxdepth 2 -type f -name "$ARTIFACT*.zip" 2>/dev/null)
  done
  return 1
}

put_official_back() {
  local zip look="$OFFICIAL_KEPT/.opening-$STAMP" app name
  for zip in "$OFFICIAL_KEPT"/*.zip; do
    [[ -f "$zip" ]] || continue
    rm -rf "$look"
    ditto -x -k "$zip" "$look" || { rm -rf "$look"; return 1; }
    for app in "$look"/*.app; do
      [[ -d "$app" ]] || continue
      name="${app##*/}"
      [[ -d "$APPS/$name" ]] && continue
      # Not --strict: that refuses a whole app for a Finder tag or comment, which a zip carries along.
      if ! codesign --verify --deep "$app" 2>/dev/null || ! ditto "$app" "$APPS/$name"; then
        rm -rf "$look"
        return 1
      fi
    done
    rm -rf "$look"
  done
}

undo() {
  check_closed
  [[ -d "$ORIGINAL" ]] || stop "there is no copy to put back in $ORIGINAL. Nothing was changed."
  local aside="$KEEP/undone-$STAMP"
  mkdir -p "$aside"
  if [[ -d "$ORIGINAL/userdata" ]]; then
    copy_folder "$ORIGINAL/userdata" "$T3_DATA.restoring-$STAMP" || {
      rm -rf "$T3_DATA.restoring-$STAMP"
      stop "the copy of your data could not be read back. Nothing was changed."
    }
    [[ -d "$T3_DATA" ]] && mv "$T3_DATA" "$aside/userdata"
    mv "$T3_DATA.restoring-$STAMP" "$T3_DATA"
  fi
  if [[ -d "$ORIGINAL/app-profile" ]]; then
    copy_folder "$ORIGINAL/app-profile" "$APP_PROFILE.restoring-$STAMP"
    [[ -d "$APP_PROFILE" ]] && mv "$APP_PROFILE" "$aside/app-profile"
    mv "$APP_PROFILE.restoring-$STAMP" "$APP_PROFILE"
  fi
  [[ -d "$APPS/$APP_NAME" ]] && mv "$APPS/$APP_NAME" "$aside/"
  mv "$ORIGINAL" "$KEEP/before-lp-build-$STAMP"
  put_official_back || stop "your data is back as it was, but the official app could not be put back. It is in $OFFICIAL_KEPT."
  ls -d "$APPS"/T3\ Code*.app >/dev/null 2>&1 || say "No other T3 Code is in Applications, and there is no zip of one in $OFFICIAL_KEPT."
  say "UNDONE: T3 Code is as it was before the first install. What changed since is kept in $aside."
}

install_app() {
  [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || stop "this build is for a Mac with an Apple chip. Nothing was changed."
  check_closed

  work="$(mktemp -d "${TMPDIR:-/tmp}/t3code-lp.XXXXXX")"
  trap 'rm -rf "$work"' EXIT
  say "Getting the app..."
  local zip
  zip="$(get_zip "$work")" || stop "the app isn't here yet. Nothing was changed. Download $ARTIFACT at the bottom of https://github.com/$REPO/actions/runs/$RUN_ID (signed in to GitHub), then run the same line again."
  ditto -x -k "$zip" "$work/app"
  [[ -d "$work/app/$APP_NAME" ]] || stop "the download doesn't hold the app. Nothing was changed."
  codesign --verify --deep --strict "$work/app/$APP_NAME" 2>/dev/null || stop "the app is damaged. Nothing was changed."

  say "Copying your T3 Code data..."
  local copy="$ORIGINAL"
  [[ -d "$ORIGINAL" ]] && copy="$KEEP/copy-$STAMP"
  local made="$copy.making-$STAMP"
  mkdir -p "$made"
  if [[ -d "$T3_DATA" ]]; then
    copy_folder "$T3_DATA" "$made/userdata" || {
      rm -rf "$made"
      stop "your data could not be copied. Nothing was changed."
    }
  fi
  if [[ -d "$APP_PROFILE" ]]; then
    copy_folder "$APP_PROFILE" "$made/app-profile" || {
      rm -rf "$made"
      stop "the app's own settings could not be copied. Nothing was changed."
    }
  fi
  mv "$made" "$copy"

  local old=""
  if [[ -d "$APPS/$APP_NAME" ]]; then
    old="$KEEP/app-$STAMP"
    mkdir -p "$old"
    mv "$APPS/$APP_NAME" "$old/" || stop "the earlier build in Applications could not be moved. Your data is as it was."
  fi
  if ! ditto "$work/app/$APP_NAME" "$APPS/$APP_NAME" || ! codesign --verify --deep --strict "$APPS/$APP_NAME" 2>/dev/null; then
    [[ -d "$APPS/$APP_NAME" ]] && mv "$APPS/$APP_NAME" "$work/partial.app"
    [[ -n "$old" ]] && mv "$old/$APP_NAME" "$APPS/"
    stop "the app could not be put in Applications. Your data and your apps are as they were."
  fi
  if xattr -p com.apple.quarantine "$APPS/$APP_NAME" >/dev/null 2>&1; then
    say "A browser downloaded it, so macOS refuses it once: after that first try, System Settings > Privacy & Security has an Open Anyway button for it."
  fi
  say 'The first time it opens, macOS asks about "t3code Safe Storage": type your Mac password and choose Always Allow.'
  say "DONE: ${APP_NAME%.app} is in Applications, and your data is copied to $copy."
}

case "${1:-}" in
  "") install_app ;;
  --undo) undo ;;
  *) stop "only --undo is known here. Nothing was changed." ;;
esac
