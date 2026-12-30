# Shared by the areas that test sdd-setup.sh (/sdd:setup): trusted-setup and trusted-attacks.
. "$(dirname "$0")/lib.sh"

SETUP="$SCRIPT_DIR/sdd-setup.sh"
export XDG_CONFIG_HOME="$TMP_ROOT/xdg" NPM_LOG="$TMP_ROOT/npm.log" OPENSPEC_STUB_INIT_LOG="$TMP_ROOT/init.log" OPENSPEC_STUB_RAN="$TMP_ROOT/ran"

# The stub CLI, which the fake npm puts in place as `npm ci` would.
export STUB_FROM="$TMP_ROOT/stub"
mkdir -p "$STUB_FROM"
install_stub "$STUB_FROM"
bin="$TMP_ROOT/bin"
mkdir -p "$bin"
cat > "$bin/npm" <<'EOF2'
#!/bin/bash
echo "npm $*" >> "$NPM_LOG"
echo "${CODEX_HOME:-none}" > "$NPM_LOG.codex"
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
    : > "$NPM_LOG"; : > "$OPENSPEC_STUB_INIT_LOG"; rm -f "$OPENSPEC_STUB_RAN"
}
# origin takes the seed's new commit. Fetched, not pushed: a pre-push hook of whoever runs this
# may refuse main.
advance() { commit "$seed"; git -C "$origin" fetch -q "$seed" main:main; }
commit() { git -C "$1" add -A && git -C "$1" -c core.hooksPath=/dev/null commit -q -m change; }
run_setup() {
    status=0
    out="$(cd "$1" && CI="${IN_CI:-}" TF_BUILD= PATH="$bin:$PATH" bash "$SETUP" 2>&1)" || status=$?
}
last() { printf '%s\n' "$out" | tail -n 1; }
ready() { # what
    run_setup "$w"
    [ "$status" = 0 ] && [ "$(last)" = "sdd-setup: ready" ] || { echo "$out"; fail "$1: exit $status"; }
    [ -s "$OPENSPEC_STUB_INIT_LOG" ] || { echo "$out"; fail "$1: no skills generated"; }
}
person() { # what, text of the reason
    run_setup "$w"
    [ "$status" = 1 ] && [ "$(last)" = "sdd-setup: left-to-person" ] || { echo "$out"; fail "$1: exit $status"; }
    printf '%s\n' "$out" | grep -qF -- "$2" || { echo "$out"; fail "$1: reason not given: $2"; }
    nothing_ran "$1"
}
nothing_ran() { [ ! -s "$NPM_LOG" ] && [ ! -s "$OPENSPEC_STUB_INIT_LOG" ] && [ ! -e "$OPENSPEC_STUB_RAN" ] || { echo "$out"; cat "$OPENSPEC_STUB_RAN" 2>/dev/null; fail "$1: something ran"; }; }
stopped() { # what, text of the reason: the check couldn't be made
    run_setup "$w"
    [ "$status" = 3 ] && [ "$(last)" = "sdd-setup: failed" ] || { echo "$out"; fail "$1: exit $status"; }
    printf '%s\n' "$out" | grep '^- ' | grep -qF -- "$2" || { echo "$out"; fail "$1: reason not given: $2"; }
    nothing_ran "$1"
}
