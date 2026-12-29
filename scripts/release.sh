#!/bin/bash
# Tests, builds and publishes the version in Resources/Info.plist as a GitHub release.
# usage: scripts/release.sh "what changed"
set -euo pipefail
cd "$(dirname "$0")/.."
NOTES="${1:?usage: scripts/release.sh \"what changed\"}"
REPO="mxggle/SayChord"
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY to the persistent release identity}"
[[ "$SIGN_IDENTITY" != "-" ]] || exit 1
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"

[ -z "$(git status --porcelain)" ] || { echo "error: commit your changes first" >&2; exit 1; }
git fetch -q --tags origin
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then echo "error: $TAG exists already, raise the version in Resources/Info.plist" >&2; exit 1; fi

swift test --build-system native
# Not in dist/, where an installed copy may be running.
OUT=".build/github"
SIGN_IDENTITY="$SIGN_IDENTITY" OUT="$OUT" scripts/build-app.sh

ZIP="$OUT/SayChord-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --norsrc --keepParent "$OUT/SayChord.app" "$ZIP"
if LC_ALL=C grep -aEq '/Users/[^/]+/|/Volumes/[^/]+/' "$OUT/SayChord.app/Contents/MacOS/SayChord"; then
  echo "Local paths found. Build in a clean directory under /private/tmp." >&2
  exit 1
fi
git tag "$TAG"
git push -q origin HEAD "$TAG"
gh release create "$TAG" "$ZIP" --repo "$REPO" --title "$VERSION" --notes "$NOTES"
