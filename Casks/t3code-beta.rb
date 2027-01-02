# LP's own build of this fork, for LP's own Mac. It is not an official T3 Code release and is not
# offered to anyone else: the app sits in a draft release that only this repository's owner can open.

# Gets one file of a draft release with GitHub's own command, as the account it is signed in to.
class LpDraftReleaseDownloadStrategy < AbstractFileDownloadStrategy
  def fetch(timeout: nil)
    return if cached_location.exist?

    gh = which("gh", ORIGINAL_PATHS)
    raise "GitHub's command line tool is missing. Install it with: brew install gh" unless gh

    asset = meta.fetch(:data).fetch(:asset)
    ohai "Downloading T3 Code (Beta) from LP's fork"
    temporary_path.dirname.mkpath
    done = system(gh.to_s, "api", "-H", "Accept: application/octet-stream",
                  "repos/LeBonhommePharma/t3code/releases/assets/#{asset}",
                  out: temporary_path.to_s)
    unless done
      temporary_path.unlink if temporary_path.exist?
      raise "GitHub didn't hand over the app. Sign in as the fork's owner with: gh auth login"
    end
    cached_location.dirname.mkpath
    temporary_path.rename(cached_location)
  end
end

cask "t3code-beta" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/LeBonhommePharma/t3code/releases/download/mac-#{version}/T3-Code-#{version}-arm64.zip",
      using: LpDraftReleaseDownloadStrategy,
      data:  { asset: "0" }
  name "T3 Code (Beta)"
  desc "LP's unofficial build of T3 Code, with switching between plans"
  homepage "https://github.com/LeBonhommePharma/t3code"

  livecheck do
    skip "Each new build of the fork writes its own version here"
  end

  conflicts_with cask: ["t3-code", "t3-code@nightly"]
  depends_on arch: :arm64
  depends_on macos: :ventura

  app "T3 Code (Beta).app"

  # The build has no Apple developer signature, so macOS would refuse it as a download. Homebrew has
  # already matched its checksum with the one the fork's own build wrote above.
  preflight_steps do
    run "/usr/bin/xattr",
        args:         ["-dr", "com.apple.quarantine", "{{staged_path}}/T3 Code (Beta).app"],
        must_succeed: false
  end

  # Agents run inside the app. An upgrade would take it out from under them, so it waits instead.
  uninstall_preflight_steps do
    run "/bin/sh",
        args: ["-c", <<~'SH']
          if /usr/bin/pgrep -f '/T3 Code \(Beta\)\.app/Contents/MacOS/' >/dev/null; then
            echo "T3 Code is open. Quit it with Command Q, then run the same command again." >&2
            exit 1
          fi
        SH
  end
end
