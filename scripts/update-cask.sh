#!/bin/sh
# Writes the Homebrew cask for a release.
# Usage: scripts/update-cask.sh 0.1.0 <sha256 of MacRec-0.1.0.zip> path/to/Casks/macrec.rb
set -eu
version=${1#v}
sha=$2
out=$3
mkdir -p "$(dirname "$out")"
cat > "$out" <<RUBY
# Written by Phuzle/MacRec scripts/release.sh. Don't edit by hand.
cask "macrec" do
  version "$version"
  sha256 "$sha"

  url "https://github.com/Phuzle/MacRec/releases/download/v#{version}/MacRec-#{version}.zip"
  name "MacRec"
  desc "Screen recorder with separate mic and system audio tracks and auto-zoom"
  homepage "https://docs.phuzle.com/macrec"

  depends_on formula: "ffmpeg"
  depends_on macos: :sequoia

  app "MacRec.app"
  # The command line (`macrec record`, `macrec setup`…): the app's own executable, linked into Homebrew's bin.
  binary "#{appdir}/MacRec.app/Contents/MacOS/MacRec", target: "macrec"

  # Releases aren't notarized (no Developer ID yet). Without this, Gatekeeper
  # refuses to open the app Homebrew downloaded.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/MacRec.app"]
  end

  uninstall quit: "dev.phuzle.MacRec"

  # The S3 secret and the Google Drive sign-in are one login Keychain item. Not there is fine.
  zap script: {
        executable:   "/usr/bin/security",
        args:         ["delete-generic-password", "-s", "dev.phuzle.MacRec", "-a", "secrets"],
        must_succeed: false,
      },
      trash:  [
        "~/Library/Application Support/MacRec",
        "~/Library/Preferences/dev.phuzle.MacRec.plist",
      ]
end
RUBY
echo "$out -> $version"
