#!/bin/sh
# Redraws icon/slab.icns. Only needed after changing icon.swift.
set -e
cd "$(dirname "$0")"
set_dir=../build/slab.iconset
mkdir -p $set_dir
swiftc -O icon.swift -o ../build/icon
../build/icon $set_dir
iconutil -c icns $set_dir -o slab.icns
echo "wrote icon/slab.icns"
