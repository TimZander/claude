#!/usr/bin/env bash
# Run Git Hygiene Before New Work and create the working branch (in a worktree by default).
#
# Usage:
#   start-work.sh --slug <kebab-case-slug> [--id <number>] [--base <branch>] [--no-worktree]
#
# Default behavior creates a worktree at .claude/worktrees/<id>-<slug>/ on a new branch
# named branches/<id>-<slug>. With --no-worktree the branch is created in the current
# checkout via `git checkout -b`. If --id is omitted (e.g., when no tracked issue/work
# item exists), the branch is named branches/<slug>.
#
# Spec-driven repositories (the base branch has .claude/sdd-workflow.md, which the sdd plugin
# installs): the script refuses to start from the repository's default branch while it holds
# an active OpenSpec change (a folder in openspec/changes/ but archive/), because the sdd flow
# archives those first. From any other base the active changes are reported, not refused: a
# branch off a feature branch may carry its change. After creating the branch it runs the
# repository's own scripts/sdd/session-start.sh in the new checkout, so the pinned OpenSpec CLI
# and its /opsx:* commands are there; it does that only when the base is the default branch,
# since from another branch that script may be code nobody has reviewed.
#
# On success, the last lines of stdout are:
#   sdd: ...                 (spec-driven only: notes, warnings, session-start.sh's status)
#   SDD=spec-driven          (spec-driven only)
#   BRANCH=<branch>
#   WORKTREE_PATH=<path>     (only in worktree mode)
#
# Exit codes: 2 for an argument problem (a missing or invalid value, an unknown
# argument, a --base that is not a plain branch name); any other non-zero code when
# it refuses or fails later (dirty working tree, branch already exists locally or on
# origin, worktree path already exists, an active spec change on the default branch, fetch
# failure, or a git error). A failing session-start.sh is a `sdd: warning:` line, not an error.

set -euo pipefail

ID=""
SLUG=""
BASE="main"
USE_WORKTREE=1

usage() {
    cat >&2 <<USAGE
usage: $0 --slug <kebab-case-slug> [--id <number>] [--base <branch>] [--no-worktree]

Creates branches/<id>-<slug> (or branches/<slug> if --id is omitted) from clean
origin/<base>. Worktree at .claude/worktrees/<id>-<slug>/ by default; --no-worktree
creates the branch in the current checkout instead.
USAGE
}

# Print a user-supplied value safely inside an error message: shell-quoted, so
# control characters and quotes in it cannot garble the terminal.
quoted() { printf '%q' "$1"; }

# An option needs a value that is present, non-empty and not itself an option, so
# `--base --no-worktree` reports the missing value instead of swallowing the flag.
require_value() {
    if [ "$2" -lt 2 ] || [ -z "$3" ] || [ "${3#-}" != "$3" ]; then
        echo "error: $1 needs a value" >&2
        usage
        exit 2
    fi
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --id) require_value "$1" "$#" "${2:-}"; ID="$2"; shift 2;;
        --slug) require_value "$1" "$#" "${2:-}"; SLUG="$2"; shift 2;;
        --base) require_value "$1" "$#" "${2:-}"; BASE="$2"; shift 2;;
        --no-worktree) USE_WORKTREE=0; shift;;
        -h|--help) usage; exit 0;;
        *) echo "unknown arg: $1" >&2; usage; exit 2;;
    esac
done

if [ -z "$SLUG" ]; then
    echo "error: --slug is required" >&2
    usage
    exit 2
fi

# Validate slug: kebab-case only — lowercase letters, digits, internal hyphens.
# Matched with [[ =~ ]] on the whole value: grep would test each line separately,
# so a value with a newline in it could pass.
# The characters are spelled out rather than written as ranges: in some locales a
# range like [a-z] also matches uppercase or accented letters.
SLUG_CHARS='[abcdefghijklmnopqrstuvwxyz0123456789]'
SLUG_PATTERN="^$SLUG_CHARS+(-$SLUG_CHARS+)*\$"
if ! [[ $SLUG =~ $SLUG_PATTERN ]]; then
    echo "error: --slug $(quoted "$SLUG") is not kebab-case (expected lowercase letters/digits, hyphens between words, no leading or trailing hyphens)" >&2
    exit 2
fi

# Validate --base before any git command sees it: it must be a plain branch name. A value
# starting with "-" would be read as a git option, and one starting with "+" as a forced
# refspec. `check-ref-format` on the full ref rejects "..", "@{", ":", spaces, control
# characters and the other forms git refuses; the --branch form is avoided because it
# expands "@{-1}" to the previously checked-out branch. (An empty value never reaches
# here: require_value rejects it.)
case "$BASE" in
    -* | +*) base_ok=0 ;;
    *) if git check-ref-format "refs/heads/$BASE"; then base_ok=1; else base_ok=0; fi ;;
esac
if [ "$base_ok" -ne 1 ]; then
    echo "error: --base $(quoted "$BASE") is not a valid branch name (no spaces, '..', '@{', ':', '~', '^', '\\', and it must not start with '-' or '+')" >&2
    exit 2
fi

# Construct branch name and worktree dir name per the team's Branch Naming standard.
if [ -n "$ID" ]; then
    # Issue and work-item numbers: 1-10 digits with no leading zero. Matched on the
    # whole value, as for the slug, so path components, options and newlines never
    # reach a branch or worktree name.
    ID_PATTERN='^[123456789][0123456789]{0,9}$'
    if ! [[ $ID =~ $ID_PATTERN ]]; then
        echo "error: --id $(quoted "$ID") must be a number (digits only, no leading zero, at most 10 digits)" >&2
        exit 2
    fi
    BRANCH="branches/$ID-$SLUG"
    WT_DIR_NAME="$ID-$SLUG"
else
    BRANCH="branches/$SLUG"
    WT_DIR_NAME="$SLUG"
fi

# Verify we are inside a git repo.
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "error: not inside a git repository" >&2
    exit 1
fi

# Resolve the root to operate from. The two modes want different roots:
#
#   Worktree mode: the new worktree must be created under the MAIN repo's
#   .claude/worktrees/, even when this script is invoked from inside an existing
#   worktree. `git rev-parse --show-toplevel` returns the *current* worktree's root, so
#   using it here would nest the new worktree inside the current one (#155).
#   `--git-common-dir` points at the main repo's shared .git directory (always the main
#   checkout's, regardless of which worktree we're in), and its parent is the main root.
#
#   In-place mode (--no-worktree): `git checkout -b` switches the *current* checkout onto
#   the new branch, so we must operate from the worktree the user is actually in —
#   `--show-toplevel`. Using the main root here would silently switch the main checkout's
#   branch instead of the current worktree's.
if [ "$USE_WORKTREE" -eq 1 ]; then
    REPO_ROOT="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
else
    REPO_ROOT="$(git rev-parse --show-toplevel)"
fi
cd "$REPO_ROOT"

# Verify clean working tree — Git Hygiene Before New Work refuses to start on dirty state.
if ! git diff --quiet || ! git diff --cached --quiet; then
    echo "error: working tree is dirty. Commit, stash, or discard changes before starting new work." >&2
    git status --short >&2
    exit 1
fi

# Refuse to clobber an existing local branch (precise check against refs/heads/).
if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    echo "error: branch '$BRANCH' already exists locally. Pick a different slug or delete the existing branch." >&2
    exit 1
fi

# Fetch the base branch from origin. Capture stderr separately so a network failure
# is reported clearly instead of merged into stdout (same pattern resolve_app_insights.sh uses).
FETCH_ERR_FILE="$(mktemp)"
trap 'rm -f "$FETCH_ERR_FILE"' EXIT

# Fetch with an explicit refspec, and use the full remote-tracking ref below, so git never
# guesses: a bare name could also match a tag or HEAD on origin, and `origin/<base>` could
# resolve to a local branch or tag that happens to have that name.
BASE_REF="refs/remotes/origin/$BASE"
if ! git fetch origin "refs/heads/$BASE:$BASE_REF" 2>"$FETCH_ERR_FILE"; then
    echo "error: fetching branch '$BASE' from origin failed:" >&2
    cat "$FETCH_ERR_FILE" >&2
    exit 1
fi

if ! git rev-parse --verify --quiet "$BASE_REF^{commit}" >/dev/null; then
    echo "error: origin/$BASE does not exist after fetch. Verify --base is correct." >&2
    exit 1
fi

# Refuse if the target branch already exists on origin (a teammate may have pushed
# a same-named branch). Creating a divergent local copy here would silently set up
# a force-push trap. The user can rename the slug or coordinate with the original
# author before retrying.
git fetch origin "refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" 2>/dev/null || true
if git show-ref --verify --quiet "refs/remotes/origin/$BRANCH"; then
    echo "error: branch '$BRANCH' already exists on origin (someone else may have pushed it). Pick a different slug or coordinate with the original author." >&2
    exit 1
fi

# Is <path> in the base branch? The path goes to git as its own argument, never as
# "<rev>:<path>": Git Bash rewrites an argument like "refs/...:.claude/x" as a Windows path
# list ("refs\...;.claude\x"), so that form silently finds nothing there.
in_base() {
    [ -n "$(git ls-tree --name-only "$BASE_REF" -- "$1" 2>/dev/null)" ]
}

# The repository's default branch: origin/HEAD when this clone records it, else what origin
# reports, else main.
default_branch() {
    local ref
    if ref="$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)"; then
        printf '%s' "${ref#refs/remotes/origin/}"
        return
    fi
    ref="$(git ls-remote --symref origin HEAD 2>/dev/null | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$#\1#p')"
    printf '%s' "${ref:-main}"
}

# Spec-driven repositories: read the base branch itself, not the working tree, since the new
# branch starts from it. An active change is a folder in openspec/changes/ other than archive/
# whose name passes sdd's change-name rule, as `active_in` in the repository's
# scripts/sdd/sdd-archive.sh counts them (that script reads a checkout, so it can't be used
# before one exists). The rule also leaves out dot-folders, which sdd's glob skips, and the
# names git quotes, so nothing odd reaches a message.
SDD=0
SDD_RUN_SETUP=0
SDD_NOTES=""
if in_base .claude/sdd-workflow.md; then
    SDD=1
    BASE_IS_DEFAULT=0
    if [ "$BASE" = "$(default_branch)" ]; then BASE_IS_DEFAULT=1; fi
    ACTIVE_CHANGES="$( { git -c core.quotePath=true ls-tree -d --name-only "$BASE_REF" -- openspec/changes/ 2>/dev/null || true; } \
        | sed 's#^openspec/changes/##' \
        | { LC_ALL=C grep -E '^[A-Za-z0-9][A-Za-z0-9._-]*$' || true; } | { grep -vx 'archive' || true; } \
        | LC_ALL=C sort | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
    if [ -n "$ACTIVE_CHANGES" ]; then
        if [ "$BASE_IS_DEFAULT" -eq 1 ]; then
            echo "error: origin/$BASE has active spec change(s): $ACTIVE_CHANGES. The sdd flow archives them before new work from the default branch: run /sdd:archive-pr, then start again." >&2
            exit 1
        fi
        SDD_NOTES="sdd: note: origin/$BASE has active spec change(s): $ACTIVE_CHANGES. Allowed, because $BASE is not the default branch: a branch off a feature branch may carry its change."
    fi
    # The repository's session-start.sh is code from the base branch. Run it only from the
    # default branch, whose content the repository has accepted; from any other branch it
    # could be code nobody has reviewed, and this script runs without a permission prompt.
    if ! in_base scripts/sdd/session-start.sh; then
        SDD_NOTES="${SDD_NOTES:+$SDD_NOTES
}sdd: warning: scripts/sdd/session-start.sh is not in origin/$BASE, so the OpenSpec CLI and the /opsx:* commands were not set up; the repository's sdd setup is incomplete."
    elif [ "$BASE_IS_DEFAULT" -eq 1 ]; then
        SDD_RUN_SETUP=1
    else
        SDD_NOTES="${SDD_NOTES:+$SDD_NOTES
}sdd: note: scripts/sdd/session-start.sh was not run, because origin/$BASE is not the default branch. Once you have reviewed that branch, run \`bash scripts/sdd/session-start.sh\` in the new checkout to install the OpenSpec CLI and the /opsx:* commands."
    fi
fi

# Gets a spec-driven checkout ready: the repository's own session-start.sh installs the pinned
# OpenSpec CLI and generates its /opsx:* commands, which are gitignored, so a new worktree has
# neither. Only its `sdd:` lines reach stdout, with control characters removed, so it can't
# print a BRANCH= or WORKTREE_PATH= line of its own; anything else goes to stderr. A failure
# is reported as a warning, never fatal: the branch already exists by now.
sdd_ready() {
    local dir="$1" out rc=0
    if [ -n "$SDD_NOTES" ]; then printf '%s\n' "$SDD_NOTES"; fi
    if [ "$SDD_RUN_SETUP" -eq 1 ]; then
        echo "sdd: preparing the new checkout (scripts/sdd/session-start.sh; npm ci may take a few minutes)..." >&2
        out="$(bash "$dir/scripts/sdd/session-start.sh" "$dir" </dev/null)" || rc=$?
        printf '%s\n' "$out" | LC_ALL=C tr -d '\000-\010\013-\037\177' | { grep -v '^sdd: ' || true; } >&2
        printf '%s\n' "$out" | LC_ALL=C tr -d '\000-\010\013-\037\177' | { grep '^sdd: ' || true; }
        if [ "$rc" -ne 0 ]; then
            echo "sdd: warning: scripts/sdd/session-start.sh exited with status $rc, so the OpenSpec CLI and the /opsx:* commands may be missing; run \`bash scripts/sdd/session-start.sh\` in the new checkout to see why."
        fi
    fi
    echo "SDD=spec-driven"
}

if [ "$USE_WORKTREE" -eq 1 ]; then
    WT_PATH=".claude/worktrees/$WT_DIR_NAME"
    if [ -e "$WT_PATH" ]; then
        echo "error: worktree path '$WT_PATH' already exists. Remove it (git worktree remove --force '$WT_PATH') or pick a different slug." >&2
        exit 1
    fi
    mkdir -p "$(dirname "$WT_PATH")"
    git worktree add -b "$BRANCH" "$WT_PATH" "$BASE_REF" >&2
    if [ "$SDD" -eq 1 ]; then sdd_ready "$REPO_ROOT/$WT_PATH"; fi
    echo "BRANCH=$BRANCH"
    echo "WORKTREE_PATH=$WT_PATH"
else
    # In-place: branch directly off origin/<base> so we don't depend on local <base> being current.
    git checkout -b "$BRANCH" "$BASE_REF" >&2
    if [ "$SDD" -eq 1 ]; then sdd_ready "$REPO_ROOT"; fi
    echo "BRANCH=$BRANCH"
fi
