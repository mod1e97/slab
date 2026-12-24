#!/bin/sh
# Publishes build/slab.zip as a GitHub release: ./release.sh 1.1 (after changing the version in build.sh and pushing)
set -e
cd "$(dirname "$0")"
[ -n "$1" ] && grep -q "<string>$1</string>" build.sh || { echo "usage: ./release.sh VERSION, the same as in build.sh"; exit 1; }
git fetch -q
[ -z "$(git status --porcelain)" ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "commit and push first"; exit 1; }
test/run.sh
rm -rf build/slab.app build/slab.zip; ./build.sh
ditto -c -k --keepParent build/slab.app build/slab.zip
gh release create "v$1" build/slab.zip --target "$(git rev-parse HEAD)" --title "slab $1" --notes "For Apple silicon, macOS 14 or later. Unzip and move slab to Applications.

It is not notarized by Apple, so macOS blocks the first launch: try to open it once, then allow it under System Settings → Privacy & Security → Open Anyway."
