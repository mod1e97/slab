#!/bin/sh
# Makes a folder with several repositories in $1/work: shop, shop-api (same start of the name), site, and a plain folder.
set -e
case "$1" in */slab-fixture*) ;; *) echo "refusing: $1"; exit 1;; esac
rm -rf "$1"; mkdir -p "$1/work"; cd "$1"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=t@example.com
for r in shop shop-api site; do
	git init -q --bare -b main $r.git
	git init -q -b main work/$r
	( cd work/$r
	git config user.name Test; git config user.email t@example.com
	git remote add origin ../../$r.git
	mkdir src
	echo "# $r" > README.md; echo "needle in $r" > src/index.ts; echo "only $r" > src/$r.ts
	git add -A; git commit -qm "First commit of $r"; git push -qu origin main )
done
mkdir work/notes; echo "needle in notes" > work/notes/todo.md; echo loose > work/loose.txt
echo change >> work/shop-api/README.md
echo new > work/site/one.txt; echo new > work/site/two.txt
# For test/changes.txt and nested.txt the folder is also inside a repository that ignores it, with a change of its own.
case "$1" in *changes|*nested)
	git init -q -b main .; git config user.name Test; git config user.email t@example.com
	printf '/work/\n/*.git/\n' > .gitignore; git add .gitignore; git commit -qm "Outer"; echo change > outer.txt;;
esac
case "$1" in *nested)
	for r in extra tools/shop node_modules/pkg vendor/lib deep/a/b; do git init -q -b main $r; done
	printf '/node_modules/\n/vendor/\n/deep/\n/tools/\n' >> .gitignore; git commit -qam "Outer"
	echo new > extra/x.txt
	echo "needle in tools" > tools/shop/index.ts
	( cd tools/shop; git config user.name Test; git config user.email t@example.com; git add .; git commit -qm "Other shop" );;
esac
