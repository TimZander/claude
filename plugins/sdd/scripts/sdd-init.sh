#!/usr/bin/env bash
#
# Sets up (or updates) spec-driven development with OpenSpec in a repository.
#
#   bash sdd-init.sh [--repo <dir>] [--openspec-version <x.y.z>] [--no-ci] [--no-install]
#                    [--host github|azure-devops] [--marketplace-repo <owner/repo>]
#                    [--allow-older]
#
# A repository whose .claude/sdd-version is newer than this plugin is refused, with nothing
# changed: this plugin would put older files over newer ones. Update the plugin instead, or pass
# --allow-older to go back on purpose.
#
# The host decides which CI template is installed. Without --host it is package.json's
# `sdd.host`, else azure-devops when the `origin` remote is an Azure Repos URL (read by the same
# parser /sdd:archive-pr uses, sdd-azure.mjs remote), else github; when origin can't be read, it
# stops and asks for --host. An Azure DevOps host, and any
# host given with --host, is recorded as `"sdd": { "host": ... }` in package.json, so later
# runs and /sdd:archive-pr agree on it. A --host that contradicts package.json fails: change
# the setting first.
#
# Idempotent: safe to re-run, and re-running is how a repo picks up a newer
# version of the plugin's files. Two kinds of file:
#
#   Owned by the plugin, overwritten on every run (each says so at its top):
#     scripts/sdd/*                     OpenSpec runner, archive and spec checks, base pins,
#                                       settings, the Azure DevOps archive-PR helpers,
#                                       setup.sh, the setup a person (or /sdd:setup, or
#                                       /start-work at the default branch's tip) runs:
#                                       npm ci --ignore-scripts
#                                       --include=dev, then the skills; and on GitHub only,
#                                       the CI reporter (sdd-github.mjs) and the CI-log
#                                       verdict reader (sdd-verdict.sh)
#     .claude/sdd-workflow.md           the flow agents follow, imported by CLAUDE.md, with
#                                       only this host's sections (sdd:host markers)
#     .github/workflows/sdd-checks.yml  the PR checks on GitHub (skipped with --no-ci)
#     .azure-pipelines/sdd-checks.yml   the PR checks on Azure DevOps (skipped with --no-ci)
#     .claude/sdd-version               the plugin version installed
#
#   Owned by the repo, created only when absent, then never touched:
#     openspec/conventions.md, docs/decisions/ (README and template)
#
# And edits that only ever add: package.json (pinned OpenSpec, scripts, engines.node, the
# cross-spawn override under OpenSpec, and sdd.host on Azure DevOps or when --host is given),
# .claude/settings.json (telemetry off, the plugin enabled), .gitignore (a line only where the
# repository's own .gitignore files don't already ignore what it covers), .gitattributes (Unix
# line endings for scripts/sdd/*.sh, unless the repository's rules already give them), and
# the `@.claude/sdd-workflow.md` import line in CLAUDE.md. A value the repo
# already set differently is kept and reported as a warning. The removals: the
# opt-out line /sdd:opt-out writes (scripts/optout-line.txt, matched exactly) is
# deleted from CLAUDE.md, since running this is the owner's decision to use sdd; the
# SessionStart hook sdd added to .claude/settings.json before 0.5.0, which ran the checkout's
# scripts/sdd/session-start.sh, is deleted, since the plugin's own hook (hooks/hooks.json)
# reports instead and runs nothing from the checkout; and the `prepare` script sdd added to
# package.json before 0.5.1, which ran OpenSpec on every plain `npm install`, is deleted
# (its exact value only); and plugin files sdd no longer installs here (session-start.sh,
# renamed setup.sh in 0.5.2, and on Azure DevOps the GitHub-only scripts), only while they
# still carry sdd's "Installed by the sdd plugin" header. The three rewrites: an npm script still
# set to the `bash scripts/sdd/...` value sdd wrote before 0.4.7 is moved to
# `node scripts/sdd/bash.mjs ...`, which works from cmd.exe on Windows, a `spec:check` still
# set to a value sdd wrote before 0.5.5 is moved to `node scripts/sdd/check-specs.mjs`, and an
# engines.node still set to the range sdd wrote before 0.5.13 is moved to the current one.
#
# Nothing installs the pinned OpenSpec CLI at session start: a person does, with
# `npm ci --ignore-scripts --include=dev` then `node scripts/sdd/setup-agent-skills.mjs`, once
# they have read the branch. This script's own install (skipped with --no-install) is
# `npm install --ignore-scripts --include=dev`, which also brings the lock file in line with
# the OpenSpec pin it just added, then the same skill setup. Neither runs a dependency's
# install scripts; both run the OpenSpec the lock names, so run this only on a branch whose
# package.json and package-lock.json you have read.
#
# Last line: `sdd-init: done` (with `, N warnings`), or `sdd-init: failed`.
# Exit status: 0 done, 1 failed, 2 usage error.

set -euo pipefail
# Set only by the installed scripts' own starters: here it would make sdd-archive.mjs run when it
# is only imported.
unset SDD_ARCHIVE_EXIT_BASE

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLUGIN_DIR="$(dirname "$SCRIPT_DIR")"
TEMPLATE="$PLUGIN_DIR/template"

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

fail() {
    echo "sdd-init: $*" >&2
    echo "sdd-init: failed"
    exit 1
}

repo="."
openspec_version="1.14.1"
ci=1
install=1
allow_older=0
marketplace_repo="TimZander/claude"
host=""
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) [ $# -ge 2 ] || usage; repo="$2"; shift 2 ;;
        --openspec-version) [ $# -ge 2 ] || usage; openspec_version="$2"; shift 2 ;;
        --marketplace-repo) [ $# -ge 2 ] || usage; marketplace_repo="$2"; shift 2 ;;
        --host) [ $# -ge 2 ] || usage; host="$2"; shift 2 ;;
        --no-ci) ci=0; shift ;;
        --no-install) install=0; shift ;;
        --allow-older) allow_older=1; shift ;;
        -h|--help) usage ;;
        *) echo "sdd-init: unknown argument: $1" >&2; usage ;;
    esac
done
printf '%s' "$openspec_version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' \
    || { echo "sdd-init: --openspec-version must be an exact x.y.z version" >&2; exit 2; }
case "$host" in
    ""|github|azure-devops) ;;
    *) echo "sdd-init: --host must be github or azure-devops" >&2; exit 2 ;;
esac

TMPDIR_INIT="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_INIT"' EXIT

command -v git >/dev/null || fail "git is required"
command -v node >/dev/null || fail "node (^22.13.0 || >=23.5.0) is required: OpenSpec and sdd's scripts run on it"
# Before anything reads the origin remote or writes a file: a Node.js that sdd's scripts refuse
# would make every one of them fail, below and later.
node_warning="$(node "$SCRIPT_DIR/sdd-init-json.mjs" node)" || fail "sdd can't be set up with this Node.js; nothing was changed"
root="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || fail "$repo is not inside a git repository"
cd "$root"

version="$(node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).version || "0.0.0")' \
    "$PLUGIN_DIR/.claude-plugin/plugin.json")"
if [ $allow_older -eq 0 ]; then
    # Prints the repository's version when it is newer; one that isn't x.y.z doesn't count.
    newer="$(node -e '
        const parts = x => /^(\d{1,9})\.(\d{1,9})\.(\d{1,9})$/.exec(x.trim())?.slice(1).map(Number)
        let have
        try { have = parts(require("fs").readFileSync(".claude/sdd-version", "utf8")) } catch {}
        const own = parts(process.argv[1])
        const at = have && own ? have.findIndex((x, i) => x !== own[i]) : -1
        if (at >= 0 && have[at] > own[at]) {
            process.stdout.write(have.join("."))
        }' "$version")"
    [ -z "$newer" ] || fail "this repository's sdd files are version $newer, newer than this plugin's $version: update the plugin (/plugin update sdd) and restart Claude Code, then run this again, or pass --allow-older to install the older files; nothing was changed"
fi
# The host: --host, else package.json's sdd.host, else the origin remote, else github.
pkg_host="$(node -e '
    try {
        const p = JSON.parse(require("fs").readFileSync("package.json", "utf8"))
        const h = p && p.sdd && p.sdd.host
        if (typeof h === "string") {
            process.stdout.write(h)
        }
    } catch {}' 2>/dev/null || true)"
if [ -n "$host" ]; then
    host_from="--host"
    if [ -n "$pkg_host" ] && [ "$pkg_host" != "$host" ]; then
        fail "--host $host contradicts package.json's sdd.host ($pkg_host): change the setting first"
    fi
elif [ -n "$pkg_host" ]; then
    host="$pkg_host"; host_from="package.json"
else
    # 0: an Azure Repos remote. 1, saying so: none, or another host's. Anything else, such as node
    # itself failing (also 1), is no answer.
    remote_status=0
    remote="$(node "$TEMPLATE/scripts/sdd/sdd-azure.mjs" remote 2>&1)" || remote_status=$?
    case "$remote_status:$remote" in
        0:*) host=azure-devops; host_from="the origin remote" ;;
        1:*"- this repository has no origin remote"*|1:*"- origin is not an Azure Repos remote"*) host=github; host_from="the default" ;;
        *) printf '%s\n' "$remote" >&2; fail "cannot tell whether origin is on Azure DevOps; pass --host to choose" ;;
    esac
fi
case "$host" in
    github|azure-devops) ;;
    *) fail "package.json's sdd.host is $host, not github or azure-devops" ;;
esac

# A repository sdd set up before records no host, and was set up for GitHub. Detection moving it
# to Azure DevOps is a change of host: refuse it where GitHub-only settings would then fail
# every sdd script, and say so loudly otherwise.
switched=0
if [ "$host_from" = "the origin remote" ] && [ -f .claude/sdd-version ]; then
    switched=1
    github_only="$(node -e '
        try {
            const sdd = JSON.parse(require("fs").readFileSync("package.json", "utf8")).sdd || {}
            const set = []
            if (sdd.statuses === true) {
                set.push("statuses")
            }
            if (Array.isArray(sdd.archiveVerdicts) && sdd.archiveVerdicts.length > 0) {
                set.push("archiveVerdicts")
            }
            if (sdd.specDiffComment === false) {
                set.push("specDiffComment")
            }
            process.stdout.write(set.join(", "))
        } catch {}' 2>/dev/null || true)"
    if [ -n "$github_only" ]; then
        fail "this repository was set up for GitHub, and its origin is now Azure Repos, but package.json sets GitHub-only sdd settings ($github_only). Remove them to move it to Azure DevOps, or pass --host github to keep it on GitHub"
    fi
fi

echo "Setting up sdd $version in $root (host: $host, from $host_from)"

warnings=0
note() {
    case "$1" in
        warning:*) warnings=$((warnings + 1)); echo "  $1" ;;
        *) echo "  $1" ;;
    esac
}

# --end-of-options, which the installed scripts put before every revision, needs git 2.30: an
# older git reads it as a revision, so every check fails with "... is not a commit".
if [[ "$(git version)" =~ ([0-9]+)\.([0-9]+) ]] \
    && { [ "${BASH_REMATCH[1]}" -lt 2 ] || { [ "${BASH_REMATCH[1]}" -eq 2 ] && [ "${BASH_REMATCH[2]}" -lt 30 ]; }; }; then
    note "warning: $(git version) is older than 2.30, which the sdd scripts need (--end-of-options): until git is updated, every check fails with \"... is not a commit\""
fi
[ -z "$node_warning" ] || note "$node_warning"
if [ $switched -eq 1 ]; then
    note "warning: this repository was set up for GitHub, and its origin is Azure Repos: moving it to Azure DevOps. Re-run with --host github to keep it on GitHub"
fi
# An Azure DevOps Server (on-premises) remote isn't one sdd can read: it stays on GitHub.
if [ "$host" = github ] && [ "$host_from" = "the default" ]; then
    case "$(git remote get-url origin 2>/dev/null || true)" in
        */_git/*|*/_optimized/*) note "warning: origin looks like Azure DevOps Server, which sdd doesn't support, so this is set up for GitHub; pass --host to choose" ;;
    esac
fi

# Copies a plugin-owned file, reporting added/updated/unchanged.
owned() {
    owned_from "$1" "$TEMPLATE/$1" "${2:-}"
}
# The same, from <src>.
owned_from() {
    local rel="$1" src="$2" mode="${3:-}"
    [ -f "$src" ] || fail "plugin file missing: $src (reinstall the plugin)"
    mkdir -p "$(dirname "$rel")"
    if [ ! -f "$rel" ]; then
        cp "$src" "$rel"; note "added $rel"
    elif ! cmp -s "$src" "$rel"; then
        cp "$src" "$rel"; note "updated $rel"
    fi
    [ -z "$mode" ] || chmod "$mode" "$rel"
}

# Copies a repo-owned starter file only when absent.
seed() {
    local rel="$1"
    [ -e "$rel" ] && return 0
    mkdir -p "$(dirname "$rel")"
    cp "$TEMPLATE/$rel" "$rel"
    note "added $rel"
}

# Prints <file> with only this host's sections: a block between `<!-- sdd:host <host> -->`
# and `<!-- sdd:end -->` is kept, without its markers, only on that host. Fails, naming the
# line, on a block left open, a nested or stray marker, an unknown host or a malformed marker,
# any of which would otherwise drop or leak part of the doc. CRLF line ends are read as LF.
for_host() {
    awk -v host="$host" '
        function bad(why) { print why " at line " NR > "/dev/stderr"; failed = 1; exit 1 }
        { sub(/\r$/, "") }
        /^<!-- sdd:host [a-z-]+ -->$/ {
            if (inside) { bad("a nested sdd:host") }
            if ($3 != "github" && $3 != "azure-devops") { bad("an unknown host " $3) }
            keep = ($3 == host); inside = 1; next
        }
        /^<!-- sdd:end -->$/ { if (!inside) { bad("an sdd:end with no sdd:host") } inside = 0; next }
        /<!-- *sdd:/ { bad("a malformed sdd marker") }
        !inside || keep { print }
        END { if (!failed && inside) { print "an sdd:host block not closed at the end" > "/dev/stderr"; exit 1 } }
    ' "$1"
}

# Removes a plugin file sdd no longer installs here, if it is still sdd's own (its header says
# so): a repository's own file of that name is kept, with a warning.
retire() {
    local rel="$1" why="$2"
    [ -e "$rel" ] || return 0
    if [ -f "$rel" ] && head -n 5 "$rel" | grep -q 'Installed by the sdd plugin'; then
        rm -f "$rel"; note "removed $rel ($why)"
    else
        note "warning: $rel is not sdd's, so it was kept ($why)"
    fi
}

echo "Plugin files:"
for f in openspec.sh sdd-archive.sh check-specs.sh setup.sh sdd-azure-pr.sh; do
    owned "scripts/sdd/$f" 755
done
for f in bash.mjs openspec.mjs setup-agent-skills.mjs sdd-config.mjs sdd-specs.mjs sdd-archive.mjs check-specs.mjs sdd-azure.mjs sdd-azure-pr.mjs; do
    owned "scripts/sdd/$f"
done
# GitHub-only: the commit-status reporter and the CI-log verdict reader never run on Azure DevOps.
if [ "$host" = github ]; then
    owned scripts/sdd/sdd-github.mjs
    owned scripts/sdd/sdd-verdict.sh 755
else
    retire scripts/sdd/sdd-github.mjs "GitHub only"
    retire scripts/sdd/sdd-verdict.sh "GitHub only"
fi
# A SessionStart hook of the repository's own still runs session-start.sh: keep the file, or
# that hook would fail at every session start.
if [ -e scripts/sdd/session-start.sh ] && node "$SCRIPT_DIR/sdd-init-json.mjs" session-hook .claude/settings.json; then
    note "warning: scripts/sdd/session-start.sh kept, because a SessionStart hook in .claude/settings.json runs it: point the hook at scripts/sdd/setup.sh (or drop it), then delete the file"
else
    retire scripts/sdd/session-start.sh "renamed scripts/sdd/setup.sh"
fi
# The workflow doc, with only this host's sections.
for_host "$TEMPLATE/.claude/sdd-workflow.md" > "$TMPDIR_INIT/sdd-workflow.md" 2>"$TMPDIR_INIT/host.err" \
    || fail "the plugin's .claude/sdd-workflow.md has $(head -n 1 "$TMPDIR_INIT/host.err") (reinstall the plugin)"
owned_from .claude/sdd-workflow.md "$TMPDIR_INIT/sdd-workflow.md"
if [ $ci -eq 1 ]; then
    if [ "$host" = azure-devops ]; then
        owned .azure-pipelines/sdd-checks.yml
    else
        owned .github/workflows/sdd-checks.yml
    fi
fi
if [ "$(cat .claude/sdd-version 2>/dev/null || true)" != "$version" ]; then
    printf '%s\n' "$version" > .claude/sdd-version
    note "set .claude/sdd-version to $version"
fi

echo "Repo files:"
seed openspec/conventions.md
if [ ! -d docs/decisions ]; then
    seed docs/decisions/README.md
    seed docs/decisions/template.md
fi

echo "Settings:"
while IFS= read -r line; do note "$line"; done < <(node "$SCRIPT_DIR/sdd-init-json.mjs" package package.json "$openspec_version" "$host" "$([ "$host_from" = --host ] && echo explicit || echo detected)" || echo "warning: package.json not updated")
while IFS= read -r line; do note "$line"; done < <(node "$SCRIPT_DIR/sdd-init-json.mjs" settings .claude/settings.json "$marketplace_repo" || echo "warning: .claude/settings.json not updated")

# Is <path> ignored by one of the repository's own .gitignore files? Not by .git/info/exclude
# or a personal core.excludesFile, which other clones don't have. A negated rule (`!...`) that
# wins reads as not ignored.
repo_ignores() {
    local v src pattern
    v="$(git check-ignore -v --no-index -- "$1" 2>/dev/null)" || return 1
    # <source>:<line>:<pattern>\t<path>. check-ignore exits 0 for a winning `!` rule too.
    pattern="${v#*:*:}"
    pattern="${pattern%%$'\t'*}"
    case "$pattern" in '!'*) return 1 ;; esac
    src="${v%%:*}"
    case "$src" in
        /* | [A-Za-z]:*) return 1 ;;
        .gitignore | */.gitignore) return 0 ;;
        *) return 1 ;;
    esac
}

# Each line only where the repository doesn't already ignore a path it covers, so a repository
# with `node_modules/` or `.claude/*` of its own gets no duplicate, or a line that does nothing.
touch .gitignore
while IFS='|' read -r line probe; do
    if ! grep -qxF -- "$line" .gitignore && ! repo_ignores "$probe"; then
        [ -z "$(tail -c 1 .gitignore)" ] || echo >> .gitignore
        echo "$line" >> .gitignore
        note "added $line to .gitignore"
    fi
done <<'EOF'
node_modules|node_modules/sdd-probe
.claude/skills/openspec-*/|.claude/skills/openspec-propose/SKILL.md
.claude/commands/opsx/|.claude/commands/opsx/propose.md
EOF

# Git for Windows checks text files out with Windows line endings, which break a shell script, and
# keep /sdd:setup from taking it for the default branch's. The last line that matches a file wins.
sh_attr='scripts/sdd/*.sh text eol=lf'
# Do the repository's own .gitattributes files keep the scripts' Unix line endings? Asked through an
# empty git folder, so the user's and the machine's attributes, which other clones don't have, and
# this clone's .git/info/attributes don't count.
git init -q --template= "$TMPDIR_INIT/no-attributes"
keeps_unix_endings() {
    case "$(GIT_ATTR_NOSYSTEM=1 git --git-dir="$TMPDIR_INIT/no-attributes/.git" --work-tree="$root" -c core.attributesFile=/dev/null \
        check-attr text eol -- scripts/sdd/setup.sh 2>/dev/null)" in
        *': text: unset'* | *': eol: lf') return 0 ;;
    esac
    return 1
}
if ! keeps_unix_endings; then
    if [ -L .gitattributes ]; then
        note "warning: .gitattributes is a link, which git ignores. Make it a file with the line \`$sh_attr\`, or Git for Windows gives those scripts Windows line endings and /sdd:setup refuses them"
    else
        if ! grep -qxF -- "$sh_attr" .gitattributes 2>/dev/null; then
            [ -z "$(tail -c 1 .gitattributes 2>/dev/null)" ] || echo >> .gitattributes
            echo "$sh_attr" >> .gitattributes
            note "added $sh_attr to .gitattributes"
        fi
        keeps_unix_endings || note "warning: another rule in the repository's .gitattributes files overrides \`$sh_attr\`, so those scripts can get Windows line endings, and /sdd:setup then refuses them"
    fi
fi

# An earlier opt-out would contradict the workflow import. One pass drops the exact line (not
# inside a fenced code block), the blank line it leaves behind, and blank lines it leaves at
# the end, CRLF or not, then writes the result back into the same file, so a symlinked
# CLAUDE.md stays a symlink. A CLAUDE.md that was only
# the opt-out (as /sdd:opt-out creates it) is removed, so the template below replaces it.
if [ -f CLAUDE.md ]; then
    optout_tmp="$TMPDIR_INIT/claude-md"
    removed="$(awk -v line="$(tr -d '\r' < "$SCRIPT_DIR/optout-line.txt")" -v out="$optout_tmp" '
        { l[NR] = $0; t = $0; sub(/\r$/, "", t); sub(/[ \t]+$/, "", t); b[NR] = (t == ""); m[NR] = 0 }
        # Fences as in Markdown: indented at most 3 spaces, no backtick in the info string of a
        # backtick fence, closed only by the same character, at least as long, nothing after it.
        t ~ /^(   |  | )?(```|~~~)/ {
            s = t; sub(/^ */, "", s); c = substr(s, 1, 1); n = 0
            while (substr(s, n + 1, 1) == c) n++
            rest = substr(s, n + 1)
            if (!fence && !(c == "`" && index(rest, "`"))) { fence = 1; fc = c; fl = n; next }
            if (fence && c == fc && n >= fl && rest ~ /^[ \t]*$/) { fence = 0; next }
        }
        !fence { m[NR] = (t == line) }
        END {
            k = 0; removed = 0; skip = 0
            for (i = 1; i <= NR; i++) {
                if (m[i]) { removed++; skip = (k == 0 || ob[k]); continue }
                if (skip && b[i]) { skip = 0; continue }
                skip = 0; o[++k] = l[i]; ob[k] = b[i]
            }
            if (removed) while (k > 0 && ob[k]) k--
            printf "" > out
            for (i = 1; i <= k; i++) print o[i] > out
            print removed
        }' CLAUDE.md)"
    if [ "$removed" != 0 ]; then
        if [ ! -L CLAUDE.md ] && ! awk '{ sub(/\r$/, "") } $0 != "" && $0 != "# CLAUDE.md" { f = 1 } END { exit !f }' "$optout_tmp"; then
            rm -f CLAUDE.md
        else
            cat "$optout_tmp" > CLAUDE.md
        fi
        note "removed the sdd opt-out from CLAUDE.md"
    fi
fi

import='@.claude/sdd-workflow.md'
if [ ! -f CLAUDE.md ]; then
    cat > CLAUDE.md <<EOF
# CLAUDE.md

Guidance for agents working in this repository.

## Spec-driven workflow

$import

## Project

<!-- Stack, commands, and rules specific to this repository. -->
EOF
    note "added CLAUDE.md"
elif ! grep -qxF -- "$import" CLAUDE.md; then
    { echo; echo "## Spec-driven workflow"; echo; echo "$import"; } >> CLAUDE.md
    note "added the $import import to CLAUDE.md"
    if grep -qiE 'openspec|/opsx:' CLAUDE.md; then
        note "warning: CLAUDE.md already describes an OpenSpec workflow; remove what .claude/sdd-workflow.md now covers"
    fi
fi

if [ $install -eq 1 ]; then
    command -v npm >/dev/null || fail "npm is required (or pass --no-install)"
    echo "Installing the pinned OpenSpec CLI:"
    # --ignore-scripts: no dependency's install scripts, nor the repository's own; the skills
    # are generated explicitly instead, from the OpenSpec just installed.
    OPENSPEC_TELEMETRY=0 npm install --ignore-scripts --include=dev --no-audit --no-fund >/dev/null \
        || fail "npm install --ignore-scripts failed"
    note "installed the pinned OpenSpec CLI (npm install --ignore-scripts --include=dev): no install scripts ran, the repository's own included; if it needs them, a person runs \`npm rebuild\` once they trust the lock file"
    if ! skills="$(OPENSPEC_TELEMETRY=0 node scripts/sdd/setup-agent-skills.mjs)"; then
        note "warning: generating OpenSpec's agent skills failed; run \`node scripts/sdd/setup-agent-skills.mjs\` here to see why"
    elif printf '%s\n' "$skills" | grep -q '^setup-agent-skills: skipped'; then
        note "skipped OpenSpec's skill setup: $(printf '%s\n' "$skills" | sed -n 's/^setup-agent-skills: skipped: //p' | head -n 1); run \`node scripts/sdd/setup-agent-skills.mjs\` where that isn't so"
    else
        note "ran OpenSpec's skill setup (setup-agent-skills.mjs)"
    fi
fi

if ! node scripts/sdd/sdd-config.mjs --root . --json >/dev/null 2>"$TMPDIR_INIT/config.err"; then
    note "warning: $(sed 's/^sdd-config: //' "$TMPDIR_INIT/config.err" | head -n 1); the sdd scripts fail until it is fixed"
elif [ "$(node scripts/sdd/sdd-config.mjs --root . pins)" = true ] && [ -d openspec/changes ]; then
    for d in openspec/changes/*/; do
        [ -d "$d" ] || continue
        d="${d%/}"; d="${d##*/}"
        [ "$d" = archive ] && continue
        if [ ! -f "openspec/changes/$d/base-pins.json" ]; then
            note "warning: active change $d has no base-pins.json, so check-specs fails until it has one: check its deltas still hold against the main specs, then run \`npm run spec:pin -- $d\`"
        fi
    done
fi

# A lock written before the cross-spawn override still gives OpenSpec an affected cross-spawn,
# and `npm ci` refuses it as out of sync with package.json. Checked after the install too, which
# rewrites the lock (an npm too old for `overrides` leaves it as it was).
while IFS= read -r line; do note "$line"; done < <(node "$SCRIPT_DIR/sdd-init-json.mjs" lock package.json || echo "warning: the lock file's cross-spawn was not checked")
if [ $ci -eq 1 ] && [ ! -f package-lock.json ]; then
    note "warning: no package-lock.json: sdd-checks CI runs \`npm ci\`, which needs one; create it with \`npm install --package-lock-only --ignore-scripts\` (it installs nothing and runs no scripts) and commit it"
fi

# The other host's checks, from an earlier run or a move: they no longer run, or never could.
if [ "$host" = azure-devops ] && [ -f .github/workflows/sdd-checks.yml ]; then
    note "warning: .github/workflows/sdd-checks.yml is for GitHub, and this repository is on Azure DevOps: delete it"
elif [ "$host" = github ] && [ -f .azure-pipelines/sdd-checks.yml ]; then
    note "warning: .azure-pipelines/sdd-checks.yml is for Azure DevOps, and this repository is on GitHub: delete it"
fi

if [ $warnings -gt 0 ]; then
    echo "sdd-init: done, $warnings warnings"
else
    echo "sdd-init: done"
fi
