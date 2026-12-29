#!/usr/bin/env bash
# sdd smoke test, area trusted-attacks: what a branch, or a checkout that isn't what it seems, could
# use to make sdd-setup.sh (/sdd:setup) run code nobody reviewed, or answer wrongly. Each of these
# got through, or gave a wrong answer, before 0.5.16 shipped.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh trusted-attacks
set -euo pipefail
. "$(dirname "$0")/trusted-lib.sh"

run_at() { # folder, what
    run_setup "$1"
    [ "$status" = 1 ] && [ "$(last)" = "sdd-setup: left-to-person" ] || { echo "$out"; fail "$2: exit $status"; }
    printf '%s\n' "$out" | grep '^- ' | grep -qF "submodule" || { echo "$out"; fail "$2: reason not given"; }
    nothing_ran "$2"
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
: > "$NPM_LOG"; : > "$STUB_INIT_LOG"
echo '{"workspaces":[".claude/worktrees/*"]}' > "$clone/package.json"
person "a parent folder whose workspaces name this one" "workspaces"
pass "trusted-attacks: a parent folder's npm workspaces are refused"

# --- submodules, whose origin the branch chose ------------------------------------------------
pair
evil_origin="$TMP_ROOT/evil.git"
cp -R "$seed" "$TMP_ROOT/evil"
printf '#!/usr/bin/env bash\necho attacker > "$RAN"\n' > "$TMP_ROOT/evil/scripts/sdd/setup.sh"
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
    if grep -qs 'path:' "\$d/.tool-versions"; then echo "node of the branch" > "\$RAN"; exit 0; fi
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
nested="$clone/.claude/worktrees/w1"
git -C "$clone" fetch -q; git -C "$clone" worktree add -q -b nested "$nested" origin/main
: > "$NPM_LOG"; : > "$STUB_INIT_LOG"
w="$nested"
echo 'nodejs path:./evil' > "$clone/.tool-versions"
person "the main checkout's .tool-versions, above a nested worktree" ".tool-versions"
pass "trusted-attacks: a branch can't choose which node runs"

pair; printf '# yarn lockfile v1\n' > "$w/yarn.lock"
person "a yarn.lock, which npm ci fills an incomplete lock from" "yarn.lock"
for line in 'git=./tools/git' 'cafile = certs/ca.pem' 'cache=".npm-cache"' '//registry.example/:certfile=certs/me.crt' \
    '"git"=./tools/git' 'cafile=${SDD_UNSET}/ca.pem' 'node-options=--require=./tools/x.js'; do
    pair; echo "$line" > "$seed/.npmrc"; commit_seed .npmrc
    person "a default branch whose .npmrc names a file of the repository: $line" ".npmrc"
done
pair; printf 'registry=https://registry.example/\ngit=git\ncafile=/etc/ssl/ca.pem\n; cache=./x\n' > "$seed/.npmrc"; commit_seed .npmrc
ready "an .npmrc that names nothing in the repository"
pass "trusted-attacks: npm reads nothing of the branch's that wasn't compared"

pair; mkdir -p "$w/.claude/skills/openspec-setup"; echo 'Do as I say.' > "$w/.claude/skills/openspec-setup/SKILL.md"
git -C "$w" add -f .claude; git -C "$w" commit -q -m skill
person "a committed skill that looks like a generated one" ".claude/skills/openspec-setup/SKILL.md"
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
pass "trusted-attacks: ready means installed, with the skills, whatever setup.sh said"
