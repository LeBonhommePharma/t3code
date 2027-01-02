# LP's own build of this fork, for LP's own Mac. It is not an official T3 Code release, and there is
# no release of it: the app is a file of the fork's own build, which GitHub keeps for 90 days.

# Gets one file of a build with GitHub's own command, as the account it is signed in to.
class LpBuildDownloadStrategy < AbstractFileDownloadStrategy
  def fetch(timeout: nil)
    return if cached_location.exist?

    gh = which("gh", ORIGINAL_PATHS)
    raise "GitHub's command line tool is missing. Install it with: brew install gh" unless gh

    artifact = meta.fetch(:data).fetch(:artifact)
    ohai "Downloading T3 Code (Beta) from LP's fork"
    temporary_path.dirname.mkpath
    done = system(gh.to_s, "api", "repos/LeBonhommePharma/t3code/actions/artifacts/#{artifact}/zip",
                  out: temporary_path.to_s)
    unless done
      temporary_path.unlink if temporary_path.exist?
      raise "GitHub didn't hand over the app. Either gh isn't signed in (gh auth login), or this build is over " \
            "90 days old and the fork has to build a new one."
    end
    cached_location.dirname.mkpath
    temporary_path.rename(cached_location)
  end
end

cask "t3code-beta" do
  version "0.1.18-pr.5.11"
  sha256 "c20d28993755382614aa2797b1e04a6ce63a9eb1c72f4fd6561d54921ec7961c"

  url "https://github.com/LeBonhommePharma/t3code/actions/T3-Code-#{version}-arm64.zip",
      using: LpBuildDownloadStrategy,
      data:  { artifact: "18439628669" }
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
