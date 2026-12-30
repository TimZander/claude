# Shared by the Azure DevOps areas (azure-*.sh): the JSON a stub az serves, the stub itself,
# and ado_setup/ado_scenario, which make an origin, a checkout and a PR to run
# sdd-azure-pr.sh against. Source lib.sh first.

# --- Azure DevOps: the JSON the stub az below serves ---------------------------------------
# sdd-azure.mjs's own rules (remote, pr, policies, complete-body, installed) and sdd-config.mjs's
# host settings are unit tests: scripts/unit/sdd-azure.test.mjs and sdd-config.test.mjs.
AZ="$T/sdd-azure.mjs"
sha_a=1111111111111111111111111111111111111111
sha_b=2222222222222222222222222222222222222222
# The target commit a PR's merge was computed against (lastMergeTargetCommit).
tgt_a=3333333333333333333333333333333333333333
REPO_ID=aaaaaaaa-0000-0000-0000-000000000001 PROJ_ID=bbbbbbbb-0000-0000-0000-000000000002
# A PR as `az repos pr show` prints it, with one field replaced: pr_json [<field> <JSON value>]...
pr_json() {
    node -e '
      const pr = {
        status: "active", isDraft: false, forkSource: null, autoCompleteSetBy: null,
        repository: { id: process.env.REPO_ID, name: "repo", project: { id: process.env.PROJ_ID, name: "My Project" } },
        targetRefName: "refs/heads/main", sourceRefName: "refs/heads/archive/x", mergeStatus: "succeeded",
        lastMergeSourceCommit: { commitId: process.env.sha_a },
        lastMergeTargetCommit: { commitId: process.env.tgt_a }, reviewers: [],
      }
      const a = process.argv.slice(1)
      for (let i = 0; i < a.length; i += 2) { pr[a[i]] = JSON.parse(a[i + 1]) }
      process.stdout.write(JSON.stringify(pr))
    ' "$@"
}
export REPO_ID PROJ_ID sha_a tgt_a
pol() { # type id, status[, blocking[, settings JSON[, context JSON]]]: an evaluation as az prints it
    # The settings default is set apart: bash 3.2 (macOS) keeps the backslash in "${4:-{\}}".
    local settings="${4:-}" context="${5:-}"
    [ -n "$settings" ] || settings='{}'
    # As az prints a build's evaluation: its context says whether it expired.
    [ -n "$context" ] || context='{"isExpired":false}'
    printf '{"configuration":{"isBlocking":%s,"isEnabled":true,"isDeleted":false,"type":{"id":"%s","displayName":"%s"},"settings":%s},"context":%s,"status":"%s"}' \
        "${3:-true}" "$1" "$1" "$settings" "$context" "$2"
}
mpol() { # settings JSON[, enabled]: a "Require a merge strategy" configuration as az repos policy list prints it
    printf '{"id":233,"isEnabled":%s,"isBlocking":true,"isDeleted":false,"type":{"id":"%s","displayName":"Require a merge strategy"},"settings":%s}' \
        "${2:-true}" "$MS" "$1"
}
MR=fa4e907d-c16b-4a4c-9dfa-4906e5d171dd BUILD=0609b952-1397-4640-95ec-e00a01b2c241 MS=fa4e907d-c16b-4a4c-9dfa-4916e5d171ab
RR=fd2167ab-b0be-447a-8ec8-39368250530e STATUS_POLICY=cbdc66da-9728-4af8-aada-9a5a32e4a226
body_check() { # body, JS condition on b (the body)
    printf '%s' "$1" | node -e 'const b = JSON.parse(require("fs").readFileSync(0, "utf8")); if (!(eval(process.argv[1]))) { process.exit(1) }' "$2"
}
lock_entry() { # name, version, integrity
    printf '"node_modules/%s":{"version":"%s","resolved":"https://registry.npmjs.org/%s/-/x-%s.tgz","integrity":"%s","dev":true}' "$1" "$2" "$1" "$2" "$3"
}
OS_GOOD="$(lock_entry @fission-ai/openspec 1.14.1 sha512-good)"
DEP_GOOD="$(lock_entry dep 1.0.0 sha512-dep)"
# package-lock.json as npm writes it, with the entries given.
lock_file() { # dir, entries
    printf '{"name":"x","lockfileVersion":3,"requires":true,"packages":{"":{"devDependencies":{"@fission-ai/openspec":"1.14.1"}},%s}}\n' "$2" > "$1/package-lock.json"
}
# What npm leaves after an install: its record of it (node_modules/.package-lock.json), and
# OpenSpec's own package.json.
stamp_install() { # dir, record entries, installed OpenSpec version
    printf '{"name":"x","lockfileVersion":3,"requires":true,"packages":{%s}}\n' "$2" > "$1/node_modules/.package-lock.json"
    printf '{"name":"@fission-ai/openspec","version":"%s"}\n' "$3" > "$1/node_modules/@fission-ai/openspec/package.json"
}

# --- Azure DevOps: sdd-azure-pr.sh, against a stub az and a real origin ----------------------
# An origin holds the default branch with one active change, and its archive branch. A clean
# checkout of main runs the script; its configured origin is an Azure Repos URL that git
# rewrites (insteadOf) to the local origin. ado_setup makes one, with the settings given.
ADO_URL='https://dev.azure.com/example/My%20Project/_git/repo'
ado_setup() { # package.json "sdd" settings
    ao="$TMP_ROOT/ado-origin.$RANDOM$RANDOM" && awc="$ao-checkout"
    git init -q -b main "$ao"
    git -C "$ao" config user.email test@example.com && git -C "$ao" config user.name Test
    mkdir -p "$ao/scripts" "$ao/openspec/specs/base" && cp -R "$T" "$ao/scripts/sdd"
    printf '{"sdd":%s}\n' "$1" > "$ao/package.json"
    echo node_modules > "$ao/.gitignore"
    echo ok > "$ao/openspec/specs/base/spec.md"
    lock_file "$ao" "$OS_GOOD,$DEP_GOOD"
    add_change "$ao" c-one
    git -C "$ao" add -A && git -C "$ao" commit -q -m main
    install_stub "$ao"
    git -C "$ao" checkout -q -b archive/c-one
    OPENSPEC_STUB_DATE=2026-01-01 bash "$ao/scripts/sdd/sdd-archive.sh" run -C "$ao" >/dev/null
    git -C "$ao" add -A && git -C "$ao" commit -q -m "Archive c-one"
    ahead="$(git -C "$ao" rev-parse HEAD)"
    git -C "$ao" checkout -q -b outside archive/c-one && echo changed > "$ao/README.md"
    git -C "$ao" add -A && git -C "$ao" commit -q -m outside
    outside="$(git -C "$ao" rev-parse HEAD)"
    git -C "$ao" checkout -q -b plain main && echo changed > "$ao/README.md"
    git -C "$ao" add -A && git -C "$ao" commit -q -m plain
    plain="$(git -C "$ao" rev-parse HEAD)"
    git -C "$ao" checkout -q main
    atip="$(git -C "$ao" rev-parse main)"
    git clone -q "$ao" "$awc"
    install_stub "$awc"
    stamp_install "$awc" "$OS_GOOD,$DEP_GOOD" 1.14.1
    git -C "$awc" config remote.origin.url "$ADO_URL"
    git -C "$awc" config "url.$ao.insteadOf" "$ADO_URL"
    APR="$awc/scripts/sdd/sdd-azure-pr.sh"
}

# Longer than any test waits, and short enough that one left behind goes away.
export HANG=120
azbin="$TMP_ROOT/azbin" && mkdir -p "$azbin"
cat > "$azbin/az" <<'EOF'
#!/usr/bin/env bash
# A stub az: logs every call to $AZ_LOG, and answers from the files in $AZ_FIX. The n-th call
# of a kind gets <kind>.<n>.json if there is one, else <kind>.json; <kind>.<n>.fail makes it
# fail, printing what it holds, and <kind>.<n>.hook runs first. A file named bom puts a byte order
# mark first; signed-out makes az rest fail before it sends anything, as without `az login`;
# die makes a completion touch kill-node, for die_shim, and then take a while; hang-patch makes one
# take $HANG seconds, in a program that az starts and waits for, as the real az does, and hang-read
# a read of the policies; with ignore-term, both ignore a polite stop. slow makes opening a PR, and slow-patch a completion, take 2 seconds.
printf '%s\n' "$*" >> "$AZ_LOG"
printf 'GIT_TERMINAL_PROMPT=%s\n' "${GIT_TERMINAL_PROMPT:-}" >> "$AZ_FIX/prompt.log"
printf 'PYTHONIOENCODING=%s\n' "${PYTHONIOENCODING:-}" >> "$AZ_FIX/env.log"
F="$AZ_FIX"
serve() {
    local n
    n=$(( $(cat "$F/$1.count" 2>/dev/null || echo 0) + 1 )); echo $n > "$F/$1.count"
    # A hook runs as the test would: without the no-path-conversion setting az is called with.
    [ ! -f "$F/$1.$n.hook" ] || env -u MSYS2_ARG_CONV_EXCL bash "$F/$1.$n.hook" >/dev/null 2>&1 \
        || { echo "stub az: $1 call $n's hook failed" >&2; exit 9; }
    if [ -f "$F/$1.$n.fail" ]; then echo "ERROR: stub az: $1 call $n failed" >&2; cat "$F/$1.$n.fail" >&2; exit 1; fi
    [ ! -f "$F/bom" ] || printf '\357\273\277'
    if [ -f "$F/$1.$n.json" ]; then cat "$F/$1.$n.json"; else cat "$F/$1.json"; fi
}
hang() { # hanging gets the ids of az and of what it started, as the system knows them
    [ ! -f "$F/ignore-term" ] || trap '' TERM
    if [ -r "/proc/$$/winpid" ]; then
        # A Windows program, like az's Python: Git Bash's own aren't children of what starts them.
        NODE_OPTIONS="" node -e 'require("fs").writeFileSync(process.argv[1], String(process.pid)); setTimeout(() => {}, process.env.HANG * 1000)' "$(cygpath -m "$F/started")" &
        until [ -s "$F/started" ]; do sleep 0.2; done
        echo "$(cat "/proc/$$/winpid") $(cat "$F/started")" > "$F/hanging.new"
    else
        sleep "$HANG" &
        echo "$$ $!" > "$F/hanging.new"
    fi
    mv "$F/hanging.new" "$F/hanging"
    wait
}
arg() { # the value after a flag
    local want="$1"; shift
    while [ $# -gt 0 ]; do [ "$1" != "$want" ] || { printf '%s' "$2"; return; }; shift; done
}
case "$1 $2 $3" in
    "repos pr list") serve list ;;
    "repos pr show") if [ -f "$F/patched" ]; then serve done; else serve pr; fi ;;
    "repos pr policy") [ ! -f "$F/hang-read" ] || hang; serve policies ;;
    "repos policy list") serve merge-policies ;;
    "repos show --org") serve repo ;;
    "extension show --name")
        [ ! -f "$F/no-extension" ] || { echo "ERROR: The extension azure-devops is not installed." >&2; exit 1; }
        echo '{"name":"azure-devops"}' ;;
    rest*)
        method="$(arg --method "$@")"; body="$(arg --body "$@")"; body="${body#@}"
        [ ! -f "$F/signed-out" ] || { echo "ERROR: Please run 'az login' to setup account." >&2; exit 1; }
        printf 'rest %s %s\n' "$method" "$(arg --url "$@")" >> "$F/rest.log"
        case "$method" in
            patch)
                [ ! -f "$F/refuse" ] || { echo 'ERROR: Conflict({"message":"TF401181: The pull request was updated","typeKey":"X"})' >&2; exit 1; }
                [ ! -f "$F/slow-patch" ] || { touch "$F/patching"; sleep 2; }
                cp "$body" "$F/body.json" || exit 9; touch "$F/patched"
                [ ! -f "$F/die" ] || { touch "$F/kill-node"; sleep 2; }
                [ ! -f "$F/hang-patch" ] || hang
                [ ! -f "$F/lost" ] || { echo "ERROR: ('Connection aborted.', RemoteDisconnected('Remote end closed connection without response'))" >&2; exit 1; }
                echo '{}' ;;
            post)
                [ ! -f "$F/slow" ] || { touch "$F/posting"; sleep 2; }
                [ ! -f "$F/refuse" ] || { echo 'ERROR: Conflict({"message":"TF401179: An active pull request already exists","typeKey":"X"})' >&2; exit 1; }
                cp "$body" "$F/create-body.json" || exit 9; serve created ;;
            *) echo "stub az: unexpected rest $method" >&2; exit 9 ;;
        esac ;;
    *) echo "stub az: unexpected: $*" >&2; exit 9 ;;
esac
EOF
chmod +x "$azbin/az"
# A fresh scenario: the PR (head, then field overrides), approved policies, no merge policy, a
# completion that lands exactly what was verified.
ado_scenario() {
    AZ_FIX="$TMP_ROOT/azfix.$RANDOM$RANDOM" && mkdir -p "$AZ_FIX" && AZ_LOG="$AZ_FIX/log" && : > "$AZ_LOG"
    export AZ_FIX AZ_LOG
    local head="$1"; shift
    # The PR's merge, computed against the tip.
    tgt_a="$atip"
    local branch
    branch="$(git -C "$ao" for-each-ref --points-at "$head" --format='%(refname:lstrip=2)' refs/heads | sed -n 1p)"
    sha_a="$head" pr_json sourceRefName "\"refs/heads/$branch\"" "$@" > "$AZ_FIX/pr.json"
    printf '[%s,%s]' "$(pol $MR approved)" "$(pol $BUILD approved)" > "$AZ_FIX/policies.json"
    echo '[]' > "$AZ_FIX/merge-policies.json"
    printf '{"id":"%s","name":"repo","project":{"id":"%s","name":"My Project"}}' "$REPO_ID" "$PROJ_ID" > "$AZ_FIX/repo.json"
    sha_a="$head" pr_json status '"completed"' lastMergeTargetCommit "{\"commitId\":\"$atip\"}" > "$AZ_FIX/done.json"
}
# PYTHONIOENCODING starts as a sentinel, so only the script setting it passes that check.
apr() { (cd "$awc" && PATH="$azbin:$PATH" PYTHONIOENCODING=sentinel SDD_AZ_POLL=1 SDD_AZ_WAIT_MERGE="${WM:-0}" SDD_AZ_WAIT_POLICIES="${WP:-0}" SDD_AZ_WAIT_COMPLETE="${WC:-0}" bash "$APR" "$@"); }
no_patch() { ! grep -q '^rest patch' "$AZ_FIX/rest.log" 2>/dev/null || { cat "$AZ_FIX/rest.log"; fail "$1: the PR was completed"; }; }
ends() { # state, what: the last line of the last expect_exit's output
    [ "$(tail -n 1 "$TMP_ROOT/out")" = "archive-pr: $1" ] || { cat "$TMP_ROOT/out"; fail "$2: not archive-pr: $1"; }
}
# Writes a file that kills the real sdd-azure-pr.mjs, as from outside: once $AZ_FIX/kill-node is
# there, or when it is about to delete its ref, with SDD_DIE_AT_CLEANUP. Sets DIE to the
# NODE_OPTIONS that loads it.
die_shim() {
    cat > "$TMP_ROOT/die.cjs" <<'SHIM'
if (/sdd-azure-pr\.mjs$/.test(process.argv[1] ?? '')) {
  const childProcess = require('node:child_process')
  const { existsSync } = require('node:fs')
  const die = () => process.kill(process.pid, 'SIGKILL')
  const flag = `${process.env.AZ_FIX}/kill-node`
  setInterval(() => { if (existsSync(flag)) { die() } }, 50).unref()
  const real = childProcess.spawn
  const atCleanup = process.env.SDD_DIE_AT_CLEANUP
  childProcess.spawn = (command, args, options) => {
    if (atCleanup && args.includes('update-ref')) { die() }
    return real(command, args, options)
  }
  require('node:module').syncBuiltinESMExports()
}
SHIM
    DIE="--require=$(node_path "$TMP_ROOT/die.cjs")"
}
PATCH_URL="https://dev.azure.com/example/$PROJ_ID/_apis/git/repositories/$REPO_ID/pullrequests/7?api-version=7.1"
