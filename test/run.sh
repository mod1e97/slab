#!/bin/sh
# Builds a debug version and runs the scripts next to this file, in parallel.
cd "$(dirname "$0")/.." && ./build.sh debug || exit 1
export GIT_EDITOR=false GIT_SEQUENCE_EDITOR=false # the app has to bring its own
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
all="edit keys access git conflicts files replace repos changes nested"
for t in $all; do (
	folder=/work; [ $t = nested ] && folder=
	fixture=test/fixture.sh; case $t in repos|changes|nested) fixture=test/fixture-repos.sh;; esac
	$fixture "$tmp/slab-fixture-$t" 2>&1
	SLAB_STATE="$tmp/state-$t" build/slab.app/Contents/MacOS/slab --script test/$t.txt "$tmp/slab-fixture-$t$folder" >"$tmp/$t.log" 2>&1
	echo $? >"$tmp/$t.code"
) & done; wait
status=0
test/contrast.py || status=1
for t in $all; do
	echo "== $t"; cat "$tmp/$t.log"
	[ "$(cat "$tmp/$t.code")" = 0 ] || status=1
done
exit $status
