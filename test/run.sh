#!/bin/sh
# Builds a debug version and runs the scripts next to this file, in parallel.
cd "$(dirname "$0")/.." && ./build.sh debug || exit 1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
all="edit git files replace repos changes"
for t in $all; do (
	fixture=test/fixture.sh; case $t in repos|changes) fixture=test/fixture-repos.sh;; esac
	$fixture "$tmp/slab-fixture-$t" 2>&1
	SLAB_STATE="$tmp/state-$t" build/slab.app/Contents/MacOS/slab --script test/$t.txt "$tmp/slab-fixture-$t/work" >"$tmp/$t.log" 2>&1
	echo $? >"$tmp/$t.code"
) & done; wait
status=0
for t in $all; do
	echo "== $t"; cat "$tmp/$t.log"
	[ "$(cat "$tmp/$t.code")" = 0 ] || status=1
done
exit $status
