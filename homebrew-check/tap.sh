#!/bin/bash
# Does Homebrew follow a recipe that sits on its own branch, next to a default branch without one?
set -uo pipefail
failures=0
ok() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; failures=$((failures + 1)); }
brew="$1"
"$brew" --version
work="$(mktemp -d)"
git clone -q --bare --single-branch --branch homebrew "https://github.com/$GITHUB_REPOSITORY" "$work/remote.git"
# A default branch without a recipe, as on the fork.
git clone -q "$work/remote.git" "$work/edit" && cd "$work/edit" || exit 1
git config user.name check && git config user.email check@example.invalid
git checkout -q --orphan main && git rm -rq . && echo main > main.txt && git add . && git commit -qm main && git push -q origin main
git --git-dir="$work/remote.git" symbolic-ref HEAD refs/heads/main
git checkout -q homebrew

sed '/^BREW="\$(find_brew)"/,$d' install.sh > "$work/functions.sh"
export T3LP_TAP_URL="file://$work/remote.git"
source "$work/functions.sh"
BREW="$brew"
add_tap && ok "the recipe is added and trusted" || bad "the recipe is added and trusted"
dir="$("$brew" --repository)/Library/Taps/lebonhommepharma/homebrew-t3code"
git -C "$dir" status -sb | head -2
"$brew" trust 2>&1 | head -5
shown() { "$brew" info --cask --json=v2 lebonhommepharma/t3code/t3code-beta 2>"$work/err" | jq -r '.casks[0].version'; }
first="$(shown)"; echo "version shown: $first"; head -5 "$work/err"
[[ -n "$first" && "$first" != null ]] && ok "Homebrew reads the recipe" || bad "Homebrew reads the recipe"

sed -i -E 's/^(  version )"[^"]*"/\1"9.9.9-pr.5.9"/' Casks/t3code-beta.rb
git commit -qam "new version" && git push -q origin homebrew
unset HOMEBREW_NO_AUTO_UPDATE
"$brew" update 2>&1 | tail -5
[[ "$(shown)" == "9.9.9-pr.5.9" ]] && ok "brew update brings a new version" || bad "brew update brings a new version: $(shown)"
git -C "$dir" status -sb | head -2
add_tap && ok "adding it again is fine" || bad "adding it again is fine"
echo "$failures failed"; exit $((failures > 0))
