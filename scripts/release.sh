#!/bin/bash
# Builds a release on this Mac, signed with the stable certificate, and publishes it.
#
#   scripts/release.sh v0.1.0             build dist/MacRec-0.1.0.zip and a cask in dist/, nothing published
#   scripts/release.sh v0.1.0 --publish   also tag, create the GitHub release and update Phuzle/homebrew-tap
#
# Publishing pushes as whichever account gh and git use, so pick the Phuzle one:
#   GH_TOKEN=$(gh auth token -u shivamdevs) scripts/release.sh v0.1.0 --publish
# TAP_DIR is a local clone of Phuzle/homebrew-tap (default: ../homebrew-tap).
set -euo pipefail
cd "$(dirname "$0")/.."

tag=${1:?usage: scripts/release.sh vX.Y.Z [--publish]}
[[ $tag == v* ]] || tag="v$tag"
v=${tag#v}
publish=${2:-}
[[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "not a version: $tag" >&2; exit 1; }
tap=${TAP_DIR:-../homebrew-tap}
# scripts/build.sh builds the web UI with bun.
command -v bun >/dev/null 2>&1 || { echo "bun is not installed (brew install oven-sh/bun/bun); the build needs it for the web UI" >&2; exit 1; }
# The tag and the tap commit are public: sign them as the Phuzle identity, not the machine's git default.
export GIT_AUTHOR_NAME=${RELEASE_GIT_NAME:-Shivam Dewangan}
export GIT_AUTHOR_EMAIL=${RELEASE_GIT_EMAIL:-110464857+shivamdevs@users.noreply.github.com}
export GIT_COMMITTER_NAME=$GIT_AUTHOR_NAME GIT_COMMITTER_EMAIL=$GIT_AUTHOR_EMAIL

if [ "$publish" = "--publish" ]; then
  [ -z "$(git status --porcelain)" ] || { echo "commit your changes first" >&2; exit 1; }
  [ "$(git branch --show-current)" = main ] || { echo "release from main" >&2; exit 1; }
  git fetch -q origin main --tags
  [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "main isn't in step with origin/main" >&2; exit 1; }
  if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then echo "$tag already exists" >&2; exit 1; fi
  [ -z "$(git -C "$tap" status --porcelain)" ] || { echo "$tap has uncommitted changes" >&2; exit 1; }
elif [ -n "$publish" ]; then
  echo "unknown option: $publish" >&2; exit 1
fi

VERSION="$v" UNIVERSAL=1 scripts/build.sh
sig=$(codesign -dv build/MacRec.app 2>&1)
if [[ $sig == *"Signature=adhoc"* ]] && [ -z "${ALLOW_ADHOC:-}" ]; then
  echo "refusing to release an ad hoc build: users would re-grant permissions after every update." >&2
  echo "Name the release certificate in .signing-identity or SIGN_ID (README, \"Signing\"), or set ALLOW_ADHOC=1." >&2
  exit 1
fi

mkdir -p dist
zip="dist/MacRec-$v.zip"
rm -f "$zip" "$zip.sha256"
ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent build/MacRec.app "$zip"
(cd dist && shasum -a 256 "MacRec-$v.zip" > "MacRec-$v.zip.sha256")
sha=$(cut -d' ' -f1 "$zip.sha256")
scripts/update-cask.sh "$v" "$sha" dist/macrec.rb

if [ "$publish" != "--publish" ]; then
  echo "Built $zip (sha256 $sha). Run again with --publish to tag, release and update the tap."
  exit 0
fi

git tag -a "$tag" -m "MacRec $v"
git push origin "$tag"
gh release create "$tag" "$zip" "$zip.sha256" -R Phuzle/MacRec --title "MacRec $v" --generate-notes --verify-tag

git -C "$tap" pull -q --ff-only origin main
mkdir -p "$tap/Casks"
cp dist/macrec.rb "$tap/Casks/macrec.rb"
git -C "$tap" add Casks/macrec.rb
if git -C "$tap" diff --cached --quiet; then echo "the tap is already current"; exit 0; fi
git -C "$tap" commit -q -m "macrec $tag"
# Release workflows of other projects push here too, so retry if one got in first.
for _ in 1 2 3; do
  git -C "$tap" push -q origin HEAD:main && { echo "Released MacRec $v: brew install --cask phuzle/tap/macrec"; exit 0; }
  git -C "$tap" pull -q --rebase origin main
done
echo "couldn't push $tap" >&2
exit 1
