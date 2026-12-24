#!/bin/sh
# Makes a small repository with a remote, history, a merge and pending changes in $1.
set -e
case "$1" in */slab-fixture*) ;; *) echo "refusing: $1"; exit 1;; esac
rm -rf "$1"; mkdir -p "$1"; cd "$1"
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=t@example.com
git init -q --bare -b main remote.git
git init -q -b main work; cd work
git config user.name Test; git config user.email t@example.com
git remote add origin ../remote.git
mkdir -p src/lib docs
cat > src/app.ts <<'X'
import { load } from "./lib/load";

// Entry point
export class App {
	private items: Map<string, number[]> = new Map();

	constructor(readonly name: string) {}

	async run(limit = 10): Promise<void> {
		for (let i = 0; i < limit; i++) {
			const value = await load(`item-${i}`);
			if (value !== null && value.length >= 2) {
				this.items.set(value, [i, i * 2]);
			} else {
				console.log("missing", i);
			}
		}
	}
}
X
printf 'export async function load(id: string) {\n\treturn id === "" ? null : id;\n}\n' > src/lib/load.ts
printf '<?php\n\nnamespace App;\n\nfinal class User\n{\n    public function __construct(private string $name) {}\n\n    public function hello(): string\n    {\n        return "Hello {$this->name}";\n    }\n}\n' > src/User.php
printf '# Fixture\n\nSome *text* here with `code`.\n' > README.md
printf '{\n  "name": "fixture",\n  "private": true\n}\n' > package.json
printf 'node_modules\n' > .gitignore
i=0; while [ $i -lt 400 ]; do echo "line $i of a long file"; i=$((i+1)); done > docs/long.txt
git add -A; git commit -qm "First commit"; git push -qu origin main
git switch -qc feature; echo more >> README.md; git commit -qam "Describe more"
git switch -q main; echo '{}' > tsconfig.json; git add -A; git commit -qm "Add tsconfig"
git merge -q --no-edit feature; git push -q
echo local >> docs/notes.md; git add -A; git commit -qm "Local notes"
sed -i '' 's/limit = 10/limit = 25/; s/i \* 2/i * 3/' src/app.ts
echo 'const fresh = 1;' > src/new.ts
rm package.json
mkdir node_modules; echo x > node_modules/x.js
