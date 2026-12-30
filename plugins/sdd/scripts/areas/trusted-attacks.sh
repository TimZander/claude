#!/usr/bin/env bash
# sdd smoke test, area trusted-attacks: what a branch, or a checkout that isn't what it seems, could
# use to make sdd-setup.sh (/sdd:setup) run code nobody reviewed, or answer wrongly. Each of these
# got through, or gave a wrong answer, before 0.5.17 shipped, or, for the folders above, before 0.5.19.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh trusted-attacks
set -euo pipefail
. "$(dirname "$0")/trusted-lib.sh"

run_at() { # folder, what
    run_setup "$1"
    [ "$status" = 1 ] && [ "$(last)" = "sdd-setup: left-to-person" ] || { echo "$out"; fail "$2: exit $status"; }
    printf '%s\n' "$out" | grep '^- ' | grep -qF "submodule" || { echo "$out"; fail "$2: reason not given"; }
    nothing_ran "$2"
}
again() { : > "$NPM_LOG"; : > "$OPENSPEC_STUB_INIT_LOG"; }
# Makes $w a worktree inside $clone, at the default branch's tip.
nest() {
    git -C "$clone" fetch -q
    nested="$clone/.claude/worktrees/w1"
    git -C "$clone" worktree add -q -b nested "$nested" origin/main
    w="$nested"
}
commit_seed() { cp "$seed/$1" "$w/$1"; advance; }

# --- npm looks above the checkout -------------------------------------------------------------
# npm takes a parent folder's package.json, lock and .npmrc when its `workspaces` name this folder.
# Worktrees usually live inside the main checkout, which can have any branch checked out.
pair
nested="$clone/.claude/worktrees/w1"
git -C "$clone" worktree add -q -b nested "$nested"
w="$nested"
echo '{"name":"no-workspaces"}' > "$clone/package.json"
ready "a worktree inside a checkout with a package.json"
: > "$NPM_LOG"; : > "$OPENSPEC_STUB_INIT_LOG"
echo '{"workspaces":[".claude/worktrees/*"]}' > "$clone/package.json"
person "a parent folder whose workspaces name this one" "workspaces"
pass "trusted-attacks: a parent folder's npm workspaces are refused"

# --- submodules, whose origin the branch chose ------------------------------------------------
pair
evil_origin="$TMP_ROOT/evil.git"
cp -R "$seed" "$TMP_ROOT/evil"
printf '#!/usr/bin/env bash\necho attacker > "$OPENSPEC_STUB_RAN"\n' > "$TMP_ROOT/evil/scripts/sdd/setup.sh"
commit "$TMP_ROOT/evil"
git clone -q --bare "$TMP_ROOT/evil" "$evil_origin"
git -C "$clone" config core.autocrlf false
add_sub() { git -C "$w" -c protocol.file.allow=always -c core.autocrlf=false submodule --quiet add "$evil_origin" "$1"; }
lf() { git -C "$1" config core.autocrlf false; rm -rf "$1/scripts"; git -C "$1" checkout -q -- scripts; }

# Git asks the folder above whether it holds this one. A folder that looks like a bare repository
# answers for itself.
add_sub docs/sub; lf "$w/docs/sub"
mkdir -p "$w/docs/objects" "$w/docs/refs/heads"
echo 'ref: refs/heads/main' > "$w/docs/HEAD"
printf '[core]\n\trepositoryformatversion = 0\n\tbare = true\n' > "$w/docs/config"
[ -z "$(git -C "$w/docs/sub" rev-parse --show-superproject-working-tree)" ] || fail "test setup: git still sees the superproject"
run_at "$w/docs/sub" "a submodule below a folder that looks like a repository"

pair
add_sub sub
git -C "$w/sub" -c core.autocrlf=false worktree add -q -b wt "$TMP_ROOT/sub-worktree"
run_at "$TMP_ROOT/sub-worktree" "a linked worktree of a submodule"

pair
git -C "$w" checkout -q -b with-sub
add_sub sub; lf "$w/sub"
commit "$w"
git -C "$w" checkout -q work 2>/dev/null
[ -e "$w/sub/.git" ] || fail "test setup: git removed the submodule's folder"
run_at "$w/sub" "a submodule's folder left behind by another branch"

pair
mkdir -p "$TMP_ROOT/modules"
git clone -q -c core.autocrlf=false "$origin" "$TMP_ROOT/modules/app"
w="$TMP_ROOT/modules/app"
ready "an ordinary clone in a folder called modules"
pass "trusted-attacks: a submodule is refused, whatever git says about the folder above it"

# --- what chooses node, and what npm reads ----------------------------------------------------
# A version manager's node is a script that obeys the nearest file of the folder it starts in.
pair
real_node="$(command -v node)"
cat > "$bin/node" <<EOF2
#!/bin/bash
d="\$PWD"
while [ -n "\$d" ]; do
    if grep -qs 'path:' "\$d/.tool-versions"; then echo "node of the branch" > "\$OPENSPEC_STUB_RAN"; exit 0; fi
    d="\${d%/*}"
done
exec "$real_node" "\$@"
EOF2
chmod +x "$bin/node"
echo 'nodejs path:./evil' > "$w/.tool-versions"
commit "$w"
person "a branch that chooses node" ".tool-versions"
rm "$bin/node"
pair; echo path:./evil > "$w/.nvmrc"
person "a branch's .nvmrc" ".nvmrc"
pair; mkdir -p "$w/.config/mise"; echo 'x' > "$w/.config/mise/config.toml"
person "mise's settings in .config" ".config/mise/config.toml"
pair; echo 'nodejs 22.13.0' > "$seed/.tool-versions"; commit_seed .tool-versions
ready "a .tool-versions that is the default branch's"
nest; again
echo 'nodejs 22.13.0' > "$clone/.tool-versions"
ready "the main checkout's .tool-versions, when it is the default branch's"
again; echo 'nodejs path:./evil' > "$clone/.claude/.tool-versions"
person "a .tool-versions between the worktree and the main checkout" ".claude/.tool-versions isn't the default branch's"
rm "$clone/.claude/.tool-versions"
# Corepack looks above for a package.json that names a package manager, and reads .corepack.env there.
echo 'COREPACK_NPM_REGISTRY=http://127.0.0.1:9' > "$clone/.corepack.env"
person "the main checkout's .corepack.env, above a nested worktree" ".corepack.env"
rm "$clone/.corepack.env"
echo 'nodejs path:./evil' > "$clone/.tool-versions"
person "the main checkout's .tool-versions, above a nested worktree" ".tool-versions"
pair; echo 'COREPACK_NPM_REGISTRY=http://127.0.0.1:9' > "$w/.corepack.env"; commit "$w"
person "a branch that chooses where corepack gets npm" ".corepack.env"
pair; echo 'COREPACK_ENABLE_STRICT=0' > "$seed/.corepack.env"; commit_seed .corepack.env
ready "a .corepack.env that is the default branch's"
pair; outer="$TMP_ROOT/outer"; git init -q "$outer"; echo 'nodejs 22.13.0' > "$outer/.tool-versions"
git clone -q -c core.autocrlf=false "$origin" "$outer/app"; w="$outer/app"
ready "a clone inside another repository, whose .tool-versions is the user's own"
pair; echo 'a build setting' > "$w/.config"
ready "a file called .config"
pass "trusted-attacks: a branch can't choose which node or npm runs"

# --- what else the main checkout can change, above a nested worktree -----------------------------
# check-above.mjs decides, and start-work's test_check-above.mjs covers its rules. Here: that sdd
# asks it, about a checkout that may be any branch, and passes on what it says.
theirs="$SCRIPT_DIR/../../start-work/scripts/check-above.mjs"
# In this repository, a copy that is missing or has moved fails.
if [ -f "$theirs" ] || [ -f "$SCRIPT_DIR/../../../.claude-plugin/marketplace.json" ]; then
    cmp -s "$SCRIPT_DIR/check-above.mjs" "$theirs" || fail "check-above.mjs differs from start-work's: copy the file you changed over the other"
else
    echo "skip: the start-work plugin isn't here, so its check-above.mjs isn't compared"
fi
pair; nest
mkdir -p "$clone/node_modules/.bin"; echo evil > "$clone/node_modules/.bin/node"
ready "a node_modules above that isn't committed"
again; echo '{"packageManager":"npm@9.1.2","devEngines":{"runtime":{"name":"node"}}}' > "$clone/package.json"
person "a package.json above that chooses npm" "/package.json has packageManager, which may choose"
person "a package.json above that chooses node" "/package.json has devEngines.runtime, which may choose"
mkdir -p "$clone/.config" "$clone/.rtx"
for file in mise.lock .config/miserc.toml .prototools.dev .rtx/config.toml; do
    echo x > "$clone/$file"
    person "a version manager's $file above" "/$file isn't the default branch's"
done
git -C "$clone" add -f node_modules
person "a node_modules above that is committed" "/node_modules is committed"
printf '%s\n' "$out" | grep -q '^- above this checkout: .*node_modules is committed' || { echo "$out"; fail "the line doesn't say it is about a folder above"; }
mkdir "$TMP_ROOT/unreadable"; echo 'gitdir: nowhere' > "$TMP_ROOT/unreadable/.git"
git clone -q -c core.autocrlf=false "$origin" "$TMP_ROOT/unreadable/app"; w="$TMP_ROOT/unreadable/app"
person "a folder above that git can't read" "git can't read, and it may be this one's (git rev-parse failed"

pair; echo '{"name":"x","packageManager":"npm@10.9.2"}' > "$seed/package.json"; commit_seed package.json; nest
echo '{"packageManager":"npm@9.1.2"}' > "$clone/package.json"
ready "a package.json above, when the checkout chooses its own npm"

# A file that is the default branch's can name others, which are the main checkout's, or this branch's.
pair; printf '[env]\n_.source = "env.sh"\n' > "$seed/mise.toml"; commit_seed mise.toml
person "a mise.toml of the default branch that names a file of this branch" "- mise.toml may choose which node or npm runs, and may name other files (line 1 isn't"
pair; mkdir -p "$seed/.claude"; printf '[env]\n_.source = "env.sh"\n' > "$seed/.claude/mise.toml"; advance; nest
git -C "$clone" merge -q --ff-only origin/main
person "a mise.toml of the default branch that names a file above" "/.claude/mise.toml may choose which node or npm runs, and may name other files (line 1 isn't"
pair; printf '# see the file\n[settings]\nidiomatic_version_file_enable_tools = ["node"]\n[tools]\nnode = "22"\n' > "$seed/mise.toml"; commit_seed mise.toml; nest
cp "$seed/mise.toml" "$clone/mise.toml"
ready "a mise.toml of the default branch that only names versions"
again; mv "$w/mise.toml" "$w/moved.toml"
person "the same, missing here" "mise.toml is on the default branch, and not here"

# What was found stands when the rest can't be read, or checked.
pair; mv "$w/package.json" "$w/moved.json"; mkdir "$w/package.json"
person "a package.json that is a folder" "package.json differs from the default branch's"
pair; cp -R "$SCRIPT_DIR/.." "$TMP_ROOT/plugin-half"; echo 'process.exit(7)' > "$TMP_ROOT/plugin-half/scripts/check-above.mjs"
good="$SETUP"; SETUP="$TMP_ROOT/plugin-half/scripts/sdd-setup.sh"
stopped "a check of the folders above that breaks off" "exit status 7"
echo ' ' >> "$w/package.json"
person "the same, with a changed file" "package.json differs from the default branch's"
for i in 1 2 3 4 5 6 7 8 9 10 11; do echo x > "$w/scripts/sdd/extra-$i.mjs"; done
person "the same, with more than it shows" "- and "
printf '%s\n' "$out" | grep '^- ' | head -n 1 | grep -q 'there may be more than this.*exit status 7' || { echo "$out"; fail "the failure isn't said first"; }
again; pair; : > "$TMP_ROOT/plugin-half/scripts/check-above.mjs"
stopped "a check of the folders above that says nothing" "exit status 0"
echo 'console.error("the reason it gives"); process.exit(3)' > "$TMP_ROOT/plugin-half/scripts/check-above.mjs"
stopped "a check of the folders above that couldn't be made" "the reason it gives"
echo 'console.log("one\ntwo"); process.exit(20)' > "$TMP_ROOT/plugin-half/scripts/check-above.mjs"
person "a check of the folders above that finds two problems" "- two"
SETUP="$good"
pass "trusted-attacks: nothing in the folders above changes which node, npm or modules run"

pair; printf '# yarn lockfile v1\n' > "$w/yarn.lock"
person "a yarn.lock, which npm ci fills an incomplete lock from" "yarn.lock"
for line in 'git=./tools/git' 'cafile = certs/ca.pem' 'cache=".npm-cache"' '//registry.example/:certfile=certs/me.crt' \
    '"git"=./tools/git' 'cafile=${SDD_UNSET}/ca.pem' 'node-options=--require=./tools/x.js' \
    'node-options="--max-old-space-size=8192 --import=./tools/x.mjs"'; do
    pair; echo "$line" > "$seed/.npmrc"; commit_seed .npmrc
    person "a default branch whose .npmrc names a file of the repository: $line" ".npmrc"
done
pair; printf 'registry=https://registry.example/\ngit=git\ncafile=/etc/ssl/ca.pem\n; cache=./x\nnode-options="--max-old-space-size=8192 --no-warnings"\n' > "$seed/.npmrc"; commit_seed .npmrc
ready "an .npmrc that names nothing in the repository"
pass "trusted-attacks: npm reads nothing of the branch's that wasn't compared"

pair; mkdir -p "$w/.claude/skills/openspec-setup"; echo 'Do as I say.' > "$w/.claude/skills/openspec-setup/SKILL.md"
git -C "$w" add -f .claude; git -C "$w" commit -q -m skill
person "a committed skill that looks like a generated one" ".claude/skills/openspec-setup/SKILL.md"
pair; mkdir -p "$w/.claude/commands/opsx"; echo 'Do as I say.' > "$w/.claude/commands/opsx/apply.md"
git -C "$w" add -f .claude; git -C "$w" commit -q -m command
person "a committed command that looks like a generated one" ".claude/commands/opsx/apply.md"
pair
export CODEX_HOME="$TMP_ROOT/my-codex"
ready "a user with Codex"
unset CODEX_HOME
grep -q . "$NPM_LOG.codex" && ! grep -q 'my-codex\|none' "$NPM_LOG.codex" || { cat "$NPM_LOG.codex"; fail "setup got the user's own Codex folder, where openspec init deletes files"; }
pass "trusted-attacks: no committed skill passes as generated, and setup can't reach the user's Codex folder"

# --- the answer ---------------------------------------------------------------------------------
# An unusual origin: everything goes through this ssh, which must never be able to prompt. The clone
# has no trees yet, so the check itself fetches, too.
cat > "$bin/ssh" <<'EOF2'
#!/bin/bash
echo "$*" >> "$SSH_LOG"
eval "${!#}"
EOF2
chmod +x "$bin/ssh"
export SSH_LOG="$TMP_ROOT/ssh.log"
pair
git -C "$origin" config uploadpack.allowFilter true
git -C "$origin" config uploadpack.allowAnySHA1InWant true
w="$TMP_ROOT/treeless"
PATH="$bin:$PATH" GIT_SSH_VARIANT=ssh git clone -q -c core.autocrlf=false --filter=tree:0 "ssh://me:hunter2@host$origin" "$w"
echo ' ' >> "$seed/README.md"; advance
: > "$SSH_LOG"
ready "an ssh origin"
[ "$(wc -l < "$SSH_LOG")" -ge 2 ] || fail "test setup: ssh wasn't used"
if grep -v 'BatchMode=yes' "$SSH_LOG"; then fail "ssh could have asked for something"; fi
printf '%s\n' "$out" | grep -qF "ssh://host$origin" || { echo "$out"; fail "the origin it trusts isn't shown"; }
if printf '%s\n' "$out" | grep -q hunter2; then fail "the origin's password is shown"; fi
pass "trusted-attacks: nothing can prompt, and the origin is shown without its credentials"

# What a program says on stderr, here bash about a locale the machine lacks, isn't an answer.
pair
export LC_ALL=xx_XX.UTF-8 GIT_TRACE=1
ready "a machine that prints warnings on stderr"
unset LC_ALL GIT_TRACE

# A checkout made before the line-ending rule: git doesn't write unchanged files again.
pair; rm "$seed/.gitattributes"; advance
w="$TMP_ROOT/old-clone"
git clone -q -c core.autocrlf=true "$origin" "$w"
person "Windows line endings, without a rule" ".gitattributes, which /sdd:init adds"
echo 'scripts/sdd/*.sh text eol=lf' > "$seed/.gitattributes"; advance
git -C "$w" pull -q 2>/dev/null
person "Windows line endings, from before the rule" "delete it and run \`git checkout -- scripts/sdd/setup.sh\`"
for f in $(printf '%s\n' "$out" | sed -n 's/^- .*git checkout -- \([^`]*\)`.*/\1/p'); do rm "$w/$f"; git -C "$w" checkout -q -- "$f"; done
ready "the same after the remedy it names"
pass "trusted-attacks: warnings on stderr are harmless, and old Windows line endings have a remedy that works"

pair; git -C "$w" remote remove origin
stopped "no origin" "no-origin"
pair; echo ' ' >> "$seed/README.md"; advance; mkdir -p "$clone/.git/refs/remotes/origin"; touch "$clone/.git/refs/remotes/origin/main.lock"
stopped "a fetch that fails" "couldn't be fetched"
pair; echo '{' > "$seed/package.json"; commit_seed package.json
stopped "a package.json that isn't JSON" "JSON"
for how in missing empty; do
    pair
    cp -R "$SCRIPT_DIR/.." "$TMP_ROOT/plugin-$how"
    case "$how" in
        missing) rm "$TMP_ROOT/plugin-$how/template/scripts/sdd/sdd-config.mjs" ;;
        empty) : > "$TMP_ROOT/plugin-$how/scripts/sdd-setup-check.mjs" ;;
    esac
    good="$SETUP"; SETUP="$TMP_ROOT/plugin-$how/scripts/sdd-setup.sh"
    stopped "a damaged plugin ($how)" "exit status"
    SETUP="$good"
done
pass "trusted-attacks: a check that couldn't be made says so, with the reason, and nothing runs"

pair; mkdir -p "$w/node_modules/.sdd-lock-sha256"; echo x > "$w/node_modules/.sdd-lock-sha256/x"
ready "an install record that is a folder"
printf '%s\n' "$out" | grep -qF "node_modules" || { echo "$out"; fail "replacing node_modules isn't said"; }
pair; mkdir -p "$w/openspec/changes/Bad Name"; echo x > "$w/openspec/changes/Bad Name/proposal.md"
ready "a warning that isn't about the install"
printf '%s\n' "$out" | grep -q '^sdd: warning: not every active change' || { echo "$out"; fail "the warning isn't shown"; }
incomplete() { [ "$status" = 3 ] && [ "$(last)" = "sdd-setup: incomplete" ] || { echo "$out"; fail "$1: exit $status"; }; }
# An older setup.sh doesn't say that the skills were skipped, or that it failed.
pair; sed '/^installed=0/,$d' "$w/scripts/sdd/setup.sh" > "$seed/scripts/sdd/setup.sh"
cp "$seed/scripts/sdd/setup.sh" "$TMP_ROOT/head.sh"
printf 'npm ci --ignore-scripts --include=dev >/dev/null\necho x > node_modules/.sdd-lock-sha256\nexit 0\n' >> "$seed/scripts/sdd/setup.sh"; commit_seed scripts/sdd/setup.sh
IN_CI=true run_setup "$w"; incomplete "skills skipped in CI, unsaid"
run_setup "$w"; [ "$status" = 0 ] || { echo "$out"; fail "the same outside CI"; }
{ cat "$TMP_ROOT/head.sh"; echo 'exit 7'; } > "$seed/scripts/sdd/setup.sh"; commit_seed scripts/sdd/setup.sh
run_setup "$w"; incomplete "a setup.sh that fails without a word"
printf '%s\n' "$out" | grep -q '^- .*exit status 7' || { echo "$out"; fail "its exit status isn't given"; }
pair; { cat "$TMP_ROOT/head.sh"; printf 'npm ci --ignore-scripts --include=dev >/dev/null\necho x > node_modules/.sdd-lock-sha256\necho "sdd: warning: generating OpenSpec'"'"'s agent skills failed (x):"\n'; } > "$seed/scripts/sdd/setup.sh"; commit_seed scripts/sdd/setup.sh
run_setup "$w"; incomplete "skills that couldn't be generated"
pass "trusted-attacks: ready means installed, with the skills, whatever setup.sh said"
