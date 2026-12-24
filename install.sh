#!/bin/sh
# Builds slab, copies it to /Applications and adds the "slab" command. Run again to update.
set -e
cd "$(dirname "$0")"; ./build.sh
rm -rf /Applications/slab.app
cp -R build/slab.app /Applications/
mkdir -p ~/.local/bin
cat > ~/.local/bin/slab <<'S'
#!/bin/sh
# slab [folder or file]; without one, the last folder. Installed by install.sh in the slab repo.
app=/Applications/slab.app
[ $# = 0 ] && exec open -a $app
path=$(realpath "$1") || exit 1
# A running app gets the path as an event; a new one as an argument, so it starts on the right folder.
if pgrep -qf "^$app/Contents/MacOS/slab"; then exec open -a $app "$path"; else exec open -a $app --args "$path"; fi
S
chmod +x ~/.local/bin/slab
echo "installed /Applications/slab.app and ~/.local/bin/slab"
