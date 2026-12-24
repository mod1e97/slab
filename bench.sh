#!/bin/sh
# Startup and memory of build/slab.app with a folder open: ./bench.sh FOLDER [runs]
# The time runs from just before the process starts until the first frame is with the window server.
cd "$(dirname "$0")"; dir=${1:-$PWD}; n=${2:-8}
state=$(mktemp -d); export SLAB_STATE=$state; trap 'rm -rf "$state"' EXIT
i=0; while [ $i -le $n ]; do
	SLAB_T0=$(python3 -c 'import time; print(time.time_ns())') build/slab.app/Contents/MacOS/slab "$dir" 2>"$state/err" & p=$!
	sleep 1.2
	kill -0 $p || exit 1
	read -r ms w h <"$state/err"; echo "$w $h" >"$state/size" # normally written on quit
	mb=$(footprint $p 2>/dev/null | sed -n 's/.*Footprint: \([0-9]*\) MB.*/\1/p')
	kill $p; wait $p 2>/dev/null
	[ $i -gt 0 ] && echo "$ms $mb" # the first run only warms up
	i=$((i+1))
done | sort -n | awk '{t[NR]=$1; m[NR]=$2; if ($2>max) max=$2} END {printf "first frame: median %.0f ms, best %.0f, worst %.0f (%d runs); memory: %d MB at most\n", t[int((NR+1)/2)], t[1], t[NR], NR, max}'
