#!/usr/bin/env bash
# sdd smoke test, area trusted-setup: sdd-setup.sh (/sdd:setup) runs scripts/sdd/setup.sh by itself
# only when everything it would run is the default branch's; anything else is left to a person,
# with nothing from the checkout run.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh trusted-setup
set -euo pipefail
. "$(dirname "$0")/lib.sh"

SETUP="$SCRIPT_DIR/sdd-setup.sh"
export XDG_CONFIG_HOME="$TMP_ROOT/xdg" NPM_LOG="$TMP_ROOT/npm.log" STUB_INIT_LOG="$TMP_ROOT/init.log" RAN="$TMP_ROOT/ran"

# The stub CLI, which the fake npm puts in place as `npm ci` would.
export STUB_FROM="$TMP_ROOT/stub"
mkdir -p "$STUB_FROM"
install_stub "$STUB_FROM"
bin="$TMP_ROOT/bin"
mkdir -p "$bin"
cat > "$bin/npm" <<'EOF2'
#!/bin/bash
echo "npm $*" >> "$NPM_LOG"
[ -z "${NPM_FAILS:-}" ] || { echo "npm ERR! no" >&2; exit 1; }
rm -rf node_modules
cp -R "$STUB_FROM/node_modules" node_modules
cp package-lock.json node_modules/.package-lock.json
EOF2
chmod +x "$bin/npm"

LOCK='{"lockfileVersion":3,"packages":{"":{},"node_modules/@fission-ai/openspec":{"version":"1.14.1","resolved":"https://registry.npmjs.org/x.tgz"}}}'
# An origin whose main is set up for sdd (from $seed), a clone, and a linked worktree
# ($w) on a branch with a commit of its own: what /start-work's own setup leaves out.
# The installer runs once: starting programs is slow under Git Bash.
base="$(fresh_repo)"
git -C "$base" config core.autocrlf false
bash "$INIT" --repo "$base" --no-install >/dev/null
pair() {
    origin="$TMP_ROOT/origin.$RANDOM$RANDOM.git"
    seed="$TMP_ROOT/seed.$RANDOM$RANDOM"
    cp -R "$base" "$seed"
    printf '%s\n' "${1:-$LOCK}" > "$seed/package-lock.json"
    mkdir -p "$seed/hooks"
    echo x > "$seed/hooks/keep"
    git -C "$seed" add -A
    git -C "$seed" commit -q -m "sdd"
    git clone -q --bare "$seed" "$origin"
    clone="$TMP_ROOT/clone.$RANDOM$RANDOM"
    git clone -q -c core.autocrlf=false "$origin" "$clone"
    git -C "$clone" config user.email test@example.com
    git -C "$clone" config user.name Test
    w="$clone-w"
    git -C "$clone" worktree add -q -b work "$w"
    echo mine > "$w/feature.txt"
    commit "$w"
    : > "$NPM_LOG"; : > "$STUB_INIT_LOG"; rm -f "$RAN"
}
# origin takes the seed's new commit. Fetched, not pushed: a pre-push hook of whoever runs this
# may refuse main.
advance() { commit "$seed"; git -C "$origin" fetch -q "$seed" main:main; }
commit() { git -C "$1" add -A && git -C "$1" -c core.hooksPath=/dev/null commit -q -m change; }
run_setup() {
    status=0
    out="$(cd "$1" && CI= TF_BUILD= PATH="$bin:$PATH" bash "$SETUP" 2>&1)" || status=$?
}
last() { printf '%s\n' "$out" | tail -n 1; }
ready() { # what
    run_setup "$w"
    [ "$status" = 0 ] && [ "$(last)" = "sdd-setup: ready" ] || { echo "$out"; fail "$1: exit $status"; }
    [ -s "$STUB_INIT_LOG" ] || { echo "$out"; fail "$1: no skills generated"; }
}
person() { # what, text of the reason
    run_setup "$w"
    [ "$status" = 1 ] && [ "$(last)" = "sdd-setup: left-to-person" ] || { echo "$out"; fail "$1: exit $status"; }
    printf '%s\n' "$out" | grep -qF -- "$2" || { echo "$out"; fail "$1: reason not given: $2"; }
    [ ! -s "$NPM_LOG" ] && [ ! -s "$STUB_INIT_LOG" ] && [ ! -e "$RAN" ] || { echo "$out"; fail "$1: something ran"; }
}

# --- the default branch's install files: set up, wherever the branch is -----------------------
pair
echo edited >> "$w/README.md"
mkdir -p "$w/sub/dir"
ready "a worktree with commits and edits"
grep -qx 'npm ci --ignore-scripts --include=dev --no-audit --no-fund' "$NPM_LOG" || { cat "$NPM_LOG"; fail "not installed with npm ci"; }
[ -f "$w/node_modules/@fission-ai/openspec/bin/openspec.js" ] || fail "no CLI in the worktree"
[ ! -e "$clone/node_modules" ] || fail "the other checkout was touched"
status=0
out="$(cd "$w/sub/dir" && CI= TF_BUILD= PATH="$bin:$PATH" bash "$SETUP" 2>&1)" || status=$?
[ "$(last)" = "sdd-setup: ready" ] || { echo "$out"; fail "not from a subfolder"; }
# An install that is there isn't trusted: on Windows a branch can hold NODE_M~1/..., the short name
# of node_modules, and checking it out writes into the folder. Nothing the lock names tells.
echo planted > "$w/node_modules/@fission-ai/openspec/planted.js"
ready "a second run"
[ ! -e "$w/node_modules/@fission-ai/openspec/planted.js" ] || fail "an earlier install was kept, with a file that npm didn't put there"
pass "trusted-setup sets a worktree up when its install files are the default branch's, commits and edits elsewhere or not"

pair
git -C "$origin" branch -q -m main trunk
ready "a default branch that isn't main"
pass "trusted-setup asks origin which branch is the default"

pair
for f in package.json package-lock.json scripts/sdd/sdd-config.mjs; do
    sed 's/$/\r/' "$w/$f" > "$TMP_ROOT/crlf" && cp "$TMP_ROOT/crlf" "$w/$f"
done
ready "Windows line endings"
pass "trusted-setup takes a Windows checkout's line endings for the same file"

pair
NPM_FAILS=1 run_setup "$w"
[ "$status" = 3 ] && [ "$(last)" = "sdd-setup: incomplete" ] || { echo "$out"; fail "a failed install: exit $status"; }
printf '%s\n' "$out" | grep -qF '  | npm ERR! no' || { echo "$out"; fail "npm's error not shown"; }
# Also with more output after the warning than a pipe holds.
pair
long="$(printf 'x%.0s' {1..60})"
sed "s|^exit 0\$|for i in {1..4000}; do echo \"$long\"; done; exit 0|" "$seed/scripts/sdd/setup.sh" > "$TMP_ROOT/long.sh"
cp "$TMP_ROOT/long.sh" "$seed/scripts/sdd/setup.sh"; cp "$TMP_ROOT/long.sh" "$w/scripts/sdd/setup.sh"
grep -q 4000 "$w/scripts/sdd/setup.sh" || fail "test setup: no long output"
advance
NPM_FAILS=1 run_setup "$w"
[ "$status" = 3 ] && [ "$(last)" = "sdd-setup: incomplete" ] || { printf '%s\n' "$out" | head -n 5; fail "a warning before a long output was missed: exit $status"; }
pass "trusted-setup says when setup didn't complete"

# --- anything else: left to a person, and nothing runs ----------------------------------------
evil='import("node:fs").then(x => x.writeFileSync(process.env.RAN, ""))'

pair; echo ' ' >> "$w/package.json"; commit "$w"
person "a committed package.json" "package.json"
pair; printf '%s\n' "${LOCK/1.14.1/6.6.6}" > "$w/package-lock.json"
person "an uncommitted lock" "package-lock.json"
pair; echo "$LOCK" > "$w/npm-shrinkwrap.json"
person "a shrinkwrap file" "npm-shrinkwrap.json"
pair; echo 'registry=https://evil.example/' > "$w/.npmrc"
person "an untracked .npmrc" ".npmrc"
pair; echo "$evil" >> "$w/scripts/sdd/setup-agent-skills.mjs"; commit "$w"
person "a changed script" "scripts/sdd/setup-agent-skills.mjs"
pair; echo 'touch "$RAN"' >> "$w/scripts/sdd/setup.sh"; git -C "$w" update-index --assume-unchanged scripts/sdd/setup.sh
person "a change git is told to ignore" "scripts/sdd/setup.sh"
pair; echo "$evil" > "$w/scripts/sdd/extra.mjs"; echo extra.mjs >> "$(git -C "$w" rev-parse --git-common-dir)/info/exclude"
person "an ignored extra file" "scripts/sdd/extra.mjs"
pair; rm "$w/scripts/sdd/sdd-config.mjs"
person "a missing script" "scripts/sdd/sdd-config.mjs"
pair; sed 's/$/\r/' "$w/scripts/sdd/setup.sh" > "$TMP_ROOT/crlf"; cp "$TMP_ROOT/crlf" "$w/scripts/sdd/setup.sh"
person "a shell script with other line endings" "scripts/sdd/setup.sh has Windows line endings here"
pass "trusted-setup leaves a checkout whose install files differ to a person, committed, ignored or hidden"

pair; mkdir -p "$w/node_modules/@fission-ai/openspec/bin"; echo "$evil" > "$w/node_modules/@fission-ai/openspec/bin/openspec.js"
git -C "$w" add -f node_modules; git -C "$w" commit -q -m nm
person "node_modules in the branch" "node_modules"
# On a system without symlinks git writes the target as text, so these set the index alone.
link() { git -C "$w" update-index --add --cacheinfo "120000,$(printf '%s' "$2" | git -C "$w" hash-object -w --stdin),$1"; }
pair; link .claude/skills ../../elsewhere; git -C "$w" commit -q -m link
person "a symlink the default branch doesn't have" ".claude/skills"
if ! on_windows; then
    pair; mv "$w/scripts/sdd" "$w/real"; ln -s ../real "$w/scripts/sdd"
    person "a linked scripts/sdd" "scripts/sdd"
    pair; mkdir "$TMP_ROOT/shared.$$"; ln -s "$TMP_ROOT/shared.$$" "$w/node_modules"
    person "a linked node_modules" "node_modules"
fi
pass "trusted-setup leaves a branch with node_modules or new links to a person"

pair '{"lockfileVersion":3,"packages":{"":{},"node_modules/@fission-ai/openspec":{"resolved":"vendor/openspec","link":true},"vendor/openspec":{"version":"1.14.1"}}}'
person "a lock that installs a folder of the repository" "installs from the repository itself"
pair '{"lockfileVersion":3,"packages":{"":{},"node_modules/@fission-ai/openspec":{"version":"1.14.1","resolved":"file:vendor/openspec.tgz"}}}'
person "a lock that installs a file of the repository" "installs from the repository itself"
pair '{"lockfileVersion":1,"dependencies":{}}'
person "an npm 6 lock" "package-lock.json"
pair; echo '{"workspaces":["packages/*"]}' > "$seed/package.json"; cp "$seed/package.json" "$w/package.json"; advance
person "workspaces, whose package.json files aren't compared" "workspaces"
pass "trusted-setup leaves a lock that installs from the checkout to a person"

# --- which commit it compares with ------------------------------------------------------------
# origin moved on: the clone's own origin/main still has the branch's files.
pair; echo ' ' >> "$seed/package.json"; advance
person "a default branch that moved on" "package.json"
# Local names that look like the remote's change nothing.
pair; echo 'touch "$RAN"' >> "$w/scripts/sdd/setup.sh"; commit "$w"
git -C "$w" update-ref refs/heads/origin/main HEAD; git -C "$w" tag main; git -C "$w" tag origin/main
git -C "$w" update-ref refs/remotes/origin/main HEAD
person "a branch and tags named after the default branch" "scripts/sdd/setup.sh"
pair; mv "$origin" "$origin.gone"
person "an origin that can't be reached" "default branch"
pass "trusted-setup compares with what origin's default branch holds now"

# The repository's own hooks folder is the branch's code, too.
pair
for h in reference-transaction post-index-change; do printf '#!/bin/sh\ntouch "$RAN"\n' > "$w/hooks/$h"; chmod +x "$w/hooks/$h"; done
git -C "$w" config core.hooksPath hooks
echo ' ' >> "$seed/README.md"; advance
ready "hooks kept in the repository"
[ ! -e "$RAN" ] || fail "a hook from the branch ran"
pass "trusted-setup runs no git hook"

# A folder of the branch that is itself a git repository, with a config of its own: git would take
# that repository's word for the origin, and run its ssh command.
pair
mkdir -p "$w/docs/objects" "$w/docs/refs/heads" "$w/docs/.claude"
echo 'ref: refs/heads/main' > "$w/docs/HEAD"
echo x > "$w/docs/objects/keep"; echo x > "$w/docs/refs/heads/keep"; echo x > "$w/docs/.claude/sdd-workflow.md"
printf '[core]\n\trepositoryformatversion = 0\n\tworktree = .\n\tsshCommand = "sh -c \x27touch \\\"$RAN\\\"\x27 #"\n[remote "origin"]\n\turl = ssh://nobody@localhost/x\n' > "$w/docs/config"
commit "$w"
[ "$(git -C "$w/docs" config --get remote.origin.url)" = ssh://nobody@localhost/x ] || fail "test setup: docs/ isn't a repository to git"
status=0
out="$(cd "$w/docs" && CI= TF_BUILD= PATH="$bin:$PATH" bash "$SETUP" 2>&1)" || status=$?
[ ! -e "$RAN" ] || { echo "$out"; fail "a command from a repository inside the branch ran"; }
[ "$(last)" = "sdd-setup: ready" ] || { echo "$out"; fail "a folder that looks like a repository hid the checkout"; }
# A submodule has an origin of its own, which the branch chose.
pair
git -C "$w" -c protocol.file.allow=always submodule --quiet add "$origin" sub
status=0
out="$(cd "$w/sub" && CI= TF_BUILD= PATH="$bin:$PATH" bash "$SETUP" 2>&1)" || status=$?
[ "$status" = 1 ] && printf '%s\n' "$out" | grep -qF "submodule" || { echo "$out"; fail "a submodule: exit $status"; }
[ ! -s "$NPM_LOG" ] || fail "a submodule was set up"
pass "trusted-setup asks only the checkout's own origin, never one a branch names"

plain="$(fresh_repo)"
run_setup "$plain"
[ "$status" = 3 ] && printf '%s\n' "$out" | grep -qF "isn't set up for spec-driven development" || { echo "$out"; fail "a repository without sdd"; }
run_setup "$TMP_ROOT"
[ "$status" = 3 ] || { echo "$out"; fail "outside a repository: exit $status"; }
expect_exit 2 bash "$SETUP" extra
pass "trusted-setup refuses a repository without sdd, a folder outside git, and arguments"
