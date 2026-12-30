#!/usr/bin/env bash
#
# Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
#
# Sets a checkout up for spec-driven development. A person runs it once they have read the
# checkout; /start-work runs it only at the default branch's tip with nothing changed, and
# /sdd:setup only when the files that decide what it runs are the default branch's. It is not a
# hook: nothing runs it at session start. In a worktree inside another checkout, npm, corepack and
# version managers also read files in the folders above (package.json, .tool-versions, mise.toml and
# so on), and that checkout can have any branch: before running it by
# hand, check out the up-to-date default branch there, or use a worktree outside that folder.
#
#   bash scripts/sdd/setup.sh [<repo-dir>]
#
# 1. Installs the pinned OpenSpec CLI with `npm ci --ignore-scripts --include=dev`, unless
#    node_modules already holds this lock file's install: the last install here recorded the
#    SHA-256 of the package-lock.json it installed and of npm's own record of that install
#    (node_modules/.sdd-lock-sha256), and both files still have those hashes. The second one
#    catches an `npm install` run since, on another branch say. File times don't decide it: a
#    checkout, a copy or a clock can make an old install look newer than a changed lock.
#    Then generates OpenSpec's agent skills with setup-agent-skills.mjs, which runs the
#    installed OpenSpec CLI: on every run, an install or not, so skills that were deleted, or
#    failed to generate last time, come back. There is no check for missing ones: which files
#    there should be depends on the tools and on OpenSpec's version. It takes some seconds.
#    Generating runs `openspec init`, which writes more than the gitignored skills: it creates
#    openspec/config.yaml, and a .gitkeep in an empty openspec/specs/ or
#    openspec/changes/archive/, when they are missing, and removes what old OpenSpec versions
#    left: their marked blocks (OPENSPEC:START and :END markers) in files such as CLAUDE.md,
#    openspec/AGENTS.md and old command files. Commit those changes once.
#    `--ignore-scripts` keeps dependencies' install scripts from running, and nothing more: it
#    doesn't make an unreviewed lock file safe. The lock decides what package `OpenSpec` is,
#    and step 1 then runs it, and this script itself comes from the checkout. So run it only on
#    a checkout whose package.json, package-lock.json, scripts/sdd/ and any .npmrc you have read.
# 2. Prints the repository's sdd state, one `sdd:` line each: active changes waiting to be
#    archived, and whether learning mode is on.
#
# It never fails: every problem is a `sdd: warning:` line, with the last lines of a failed
# step's output quoted under it (each starts with `  | `), and it always exits 0.

root="${1:-${CLAUDE_PROJECT_DIR:-}}"
[ -n "$root" ] || root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$root" 2>/dev/null || { echo "sdd: warning: cannot enter $root"; exit 0; }

if [ ! -f .claude/sdd-workflow.md ]; then
    echo "sdd: this repository isn't set up for spec-driven development; ask the owner before running /sdd:init."
    exit 0
fi

INSTALL_HASHES=node_modules/.sdd-lock-sha256

# The SHA-256 of a file, or nothing when it can't be read.
sha256_of() {
    node -e 'process.stdout.write(require("crypto").createHash("sha256").update(require("fs").readFileSync(process.argv[1])).digest("hex"))' "$1" 2>/dev/null
}

# The hashes that identify this checkout's install: the lock's and npm's record of the install.
install_hashes() {
    local lock record
    lock="$(sha256_of package-lock.json)" && record="$(sha256_of node_modules/.package-lock.json)" && echo "$lock $record"
}

# Whether the lock pins OpenSpec. A lock that can't be read passes: npm says what is wrong with it.
lock_pins_openspec() {
    node -e '
      let lock
      try { lock = JSON.parse(require("fs").readFileSync("package-lock.json", "utf8")) } catch { process.exit(0) }
      process.exit(lock?.packages?.["node_modules/@fission-ai/openspec"] || lock?.dependencies?.["@fission-ai/openspec"] ? 0 : 1)' 2>/dev/null
}

# The last lines of a step's output, quoted, so nothing in them starts a line of ours.
quoted_tail() {
    printf '%s\n' "$1" | sed '/^[[:space:]]*$/d' | tail -n 10 | sed 's/^/  | /'
}

# 1. The pinned OpenSpec CLI, and its agent skills. Output is kept in a variable, never a file.
installed=0
if ! command -v node >/dev/null 2>&1; then
    echo "sdd: warning: node not found, so nothing was installed or generated, and the active changes weren't read."
elif [ ! -f package-lock.json ]; then
    echo "sdd: warning: no package-lock.json, so OpenSpec wasn't installed; the owner creates one with \`npm install --package-lock-only --ignore-scripts\` on a branch and commits it."
elif ! lock_pins_openspec; then
    echo "sdd: warning: package-lock.json doesn't pin @fission-ai/openspec, so nothing was installed or generated; the owner re-runs /sdd:init on a branch, then \`npm install --package-lock-only --ignore-scripts\`, and commits both."
elif hashes="$(install_hashes)" && [ -f node_modules/@fission-ai/openspec/bin/openspec.js ] \
    && [ "$(cat "$INSTALL_HASHES" 2>/dev/null)" = "$hashes" ]; then
    installed=1
elif ! command -v npm >/dev/null 2>&1; then
    echo "sdd: warning: npm not found, so nothing was installed or generated."
elif out="$(OPENSPEC_TELEMETRY=0 npm ci --ignore-scripts --include=dev --no-audit --no-fund 2>&1)"; then
    # npm ci empties node_modules first, so a failed install never leaves the hashes behind.
    if hashes="$(install_hashes)"; then
        printf '%s\n' "$hashes" > "$INSTALL_HASHES" 2>/dev/null || true
    fi
    installed=1
    echo "sdd: installed the pinned OpenSpec CLI (npm ci --ignore-scripts --include=dev; no install scripts ran: if the project needs them, a person runs \`npm rebuild\` once they trust the lock file)."
else
    echo "sdd: warning: \`npm ci --ignore-scripts --include=dev\` failed:"
    quoted_tail "$out"
fi
if [ $installed -eq 1 ]; then
    if ! out="$(OPENSPEC_TELEMETRY=0 node scripts/sdd/setup-agent-skills.mjs 2>&1)"; then
        echo "sdd: warning: generating OpenSpec's agent skills failed (\`node scripts/sdd/setup-agent-skills.mjs\`):"
        quoted_tail "$out"
    else
        # Skipped (in CI, say) or only partly generated: some may be missing, so say it.
        printf '%s\n' "$out" | sed -n "s/^setup-agent-skills: skipped: /sdd: warning: OpenSpec's agent skills were not generated: /p; s/^setup-agent-skills: warning: /sdd: warning: /p"
    fi
fi

# 2. State. Without node, the active changes can't be read, and step 1 said so.
active_status=0 active=""
if command -v node >/dev/null 2>&1; then
    active="$(bash scripts/sdd/sdd-archive.sh active 2>/dev/null)" || active_status=$?
fi
active="$(printf '%s' "$active" | tr '\n' ' ' | sed 's/ *$//')"
if [ -n "$active" ]; then
    echo "sdd: active change(s) on this branch: $active."
fi
if [ $active_status -ne 0 ]; then
    # It prints the changes it could read, so there may be more. Run again for the reason alone.
    echo "sdd: warning: not every active change could be read (\`bash scripts/sdd/sdd-archive.sh active\` failed):"
    quoted_tail "$(bash scripts/sdd/sdd-archive.sh active 2>&1 >/dev/null)"
fi
if grep -qiE '^[^a-z]*ADR detail: *learning' CLAUDE.md 2>/dev/null; then
    echo "sdd: learning mode is on (ADR detail: learning): record decisions in full and add lessons."
fi
exit 0
