#!/usr/bin/env bash
# Run Git Hygiene Before New Work and create the working branch (in a worktree by default).
#
# Usage:
#   start-work.sh --slug <kebab-case-slug> [--id <number>] [--base <branch>] [--no-worktree]
#   start-work.sh --sdd-setup
#
# Default behavior creates a worktree at .claude/worktrees/<id>-<slug>/ on a new branch
# named branches/<id>-<slug>. With --no-worktree the branch is created in the current
# checkout via `git checkout -b`. If --id is omitted (e.g., when no tracked issue/work
# item exists), the branch is named branches/<slug>. Without --base the branch starts from
# origin's default branch (main when origin doesn't say).
#
# Spec-driven repositories (the base branch has .claude/sdd-workflow.md, which the sdd plugin
# installs): the script refuses to start from origin's default branch while it holds an
# active OpenSpec change (a folder in openspec/changes/ other than archive/), because the sdd
# flow archives those first. From any other base the active changes are reported, not
# refused: a branch off a feature branch may carry its change.
#
# The new checkout still needs the pinned OpenSpec CLI and its /opsx:* commands, which are
# gitignored. The repository's own scripts/sdd/session-start.sh installs them, and running it
# can take minutes (npm ci), so it is a second call made after this one has reported the
# branch: `start-work.sh --sdd-setup`, run inside the new checkout. This call prints
# SDD_SETUP=run only when the base is origin's default branch: that script is repository
# code and start-work runs without a permission prompt, so from any other branch it is left
# to the user to run once they have read that branch.
#
# On success, the last lines of stdout are:
#   sdd: ...                 (spec-driven only: notes and warnings)
#   SDD_SETUP=run            (spec-driven only, when the base is origin's default branch)
#   SDD=spec-driven          (spec-driven only)
#   BRANCH=<branch>
#   WORKTREE_PATH=<path>     (only in worktree mode)
#
# --sdd-setup runs the current checkout's committed scripts/sdd/session-start.sh and prints
# its `sdd:` lines on stdout (printable ASCII only); its other output goes to stderr, each
# line prefixed `sdd-setup| `. A failing session-start.sh is a `sdd: warning:` line.
#
# Exit codes: 2 for an argument problem (a missing or invalid value, an unknown
# argument, a --base that is not a plain branch name); any other non-zero code when
# it refuses or fails later (dirty working tree, branch already exists locally or on
# origin, worktree path already exists, an active spec change on the default branch, fetch
# failure, a --sdd-setup checkout without a committed session-start.sh, or a git error).

set -euo pipefail

ID=""
SLUG=""
BASE=""
USE_WORKTREE=1
SDD_SETUP_MODE=0

usage() {
    cat >&2 <<USAGE
usage: $0 --slug <kebab-case-slug> [--id <number>] [--base <branch>] [--no-worktree]
       $0 --sdd-setup

Creates branches/<id>-<slug> (or branches/<slug> if --id is omitted) from clean
origin/<base> (default: origin's default branch). Worktree at
.claude/worktrees/<id>-<slug>/ by default; --no-worktree creates the branch in the
current checkout instead. --sdd-setup prepares the current checkout of a spec-driven
repository by running its committed scripts/sdd/session-start.sh.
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
        --sdd-setup) SDD_SETUP_MODE=1; shift;;
        -h|--help) usage; exit 0;;
        *) echo "unknown arg: $1" >&2; usage; exit 2;;
    esac
done

# Keeps only printable ASCII and newlines, so text from the repository's script can't carry
# terminal escapes, carriage returns or look-alike characters.
printable() { LC_ALL=C tr -cd '\n\040-\176'; }

# --sdd-setup: run the current checkout's own session-start.sh. Only a committed, unmodified,
# regular file is run, so what runs is what the branch holds. Its `sdd:` lines go to stdout;
# everything else, its stderr included, goes to stderr marked `sdd-setup| `, so no line of its
# output can pass for one of this script's KEY= lines. A failure is a warning, never fatal.
run_sdd_setup() {
    local root mode out rc=0
    if ! root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
        echo "error: --sdd-setup must run inside the new checkout" >&2
        exit 1
    fi
    cd "$root"
    mode="$(git ls-files -s -- scripts/sdd/session-start.sh | awk '{ print $1 }')"
    case "$mode" in
        100644 | 100755) ;;
        *) echo "error: scripts/sdd/session-start.sh is not a committed regular file in this checkout" >&2; exit 1 ;;
    esac
    if ! git diff --quiet HEAD -- scripts/sdd/session-start.sh; then
        echo "error: scripts/sdd/session-start.sh has uncommitted changes; --sdd-setup runs only the committed copy" >&2
        exit 1
    fi
    echo "sdd: preparing this checkout (scripts/sdd/session-start.sh; npm ci may take a few minutes)..." >&2
    out="$(bash scripts/sdd/session-start.sh "$root" 2>&1 </dev/null)" || rc=$?
    out="$(printf '%s\n' "$out" | printable)"
    printf '%s\n' "$out" | { grep -v -e '^sdd: ' -e '^$' || true; } | sed 's/^/sdd-setup| /' >&2
    printf '%s\n' "$out" | { grep '^sdd: ' || true; }
    if [ "$rc" -ne 0 ]; then
        echo "sdd: warning: scripts/sdd/session-start.sh exited with status $rc, so the OpenSpec CLI and the /opsx:* commands may be missing; run \`bash scripts/sdd/session-start.sh\` to see why."
    fi
}

if [ "$SDD_SETUP_MODE" -eq 1 ]; then
    if [ -n "$SLUG$ID$BASE" ] || [ "$USE_WORKTREE" -eq 0 ]; then
        echo "error: --sdd-setup takes no other arguments" >&2
        exit 2
    fi
    run_sdd_setup
    exit 0
fi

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
# expands "@{-1}" to the previously checked-out branch. (A --base given with an empty value
# never reaches here: require_value rejects it. No --base at all is resolved later.)
valid_branch_name() {
    case "$1" in
        -* | +*) return 1 ;;
        *) git check-ref-format "refs/heads/$1" ;;
    esac
}
if [ -n "$BASE" ] && ! valid_branch_name "$BASE"; then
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

# Origin's default branch, as origin reports it now; empty when origin doesn't say (an unborn
# HEAD, a server that sends no symref, an unreachable origin). A clone's own
# refs/remotes/origin/HEAD is not used: it is set at clone time and goes stale when the
# repository's default branch changes.
origin_default_branch() {
    local ref
    ref="$(git ls-remote --symref origin HEAD 2>/dev/null \
        | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]]*HEAD$#\1#p' | sed -n '1p')"
    if [ -n "$ref" ] && valid_branch_name "$ref"; then
        printf '%s' "$ref"
    fi
}
DEFAULT_BRANCH="$(origin_default_branch)"
if [ -z "$BASE" ]; then
    BASE="${DEFAULT_BRANCH:-main}"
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

# The base branch's entries at <path>, one "<mode> <type> <object>\t<path>" line each. The
# path goes to git as its own argument, never as "<rev>:<path>": Git Bash rewrites an argument
# like "refs/...:.claude/x" as a Windows path list ("refs\...;.claude\x"), so that form silently
# finds nothing there. --full-tree reads paths from the top of the tree whatever the directory.
base_entry() {
    git -c core.quotePath=true ls-tree --full-tree "$BASE_REF" -- "$1" 2>/dev/null || true
}

# Spec-driven repositories: read the base branch itself, not the working tree, since the new
# branch starts from it.
SDD=0
SDD_SETUP=0
SDD_NOTES=""
add_note() { SDD_NOTES="$SDD_NOTES$1"$'\n'; }
if [ -n "$(base_entry .claude/sdd-workflow.md)" ]; then
    SDD=1
    BASE_IS_DEFAULT=0
    if [ -n "$DEFAULT_BRANCH" ] && [ "$BASE" = "$DEFAULT_BRANCH" ]; then BASE_IS_DEFAULT=1; fi

    # An active change is any folder in openspec/changes/ other than archive/, as the sdd
    # flow's "Start clean" step says; dot-folders are left out, as the `*/` glob in the
    # repository's scripts/sdd/sdd-archive.sh leaves them out. That script also checks each
    # name against the repository's change-name rule, and /sdd:archive-pr stops at a folder
    # that breaks it, so such folders are named separately: they need fixing by hand. Names
    # come as git prints them (core.quotePath, forced on in base_entry so a user setting can't
    # turn it off), so control characters arrive quoted.
    CHANGE_FOLDERS="$(git -c core.quotePath=true ls-tree -d --name-only --full-tree "$BASE_REF" -- openspec/changes/ 2>/dev/null \
        | sed 's#^openspec/changes/##' | { grep -v -e '^archive$' -e '^\.' || true; } | LC_ALL=C sort || true)"
    if [ -n "$CHANGE_FOLDERS" ]; then
        ACTIVE_CHANGES="$(printf '%s\n' "$CHANGE_FOLDERS" | printable | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
        ODD_FOLDERS="$(printf '%s\n' "$CHANGE_FOLDERS" | { LC_ALL=C grep -vE '^[A-Za-z0-9][A-Za-z0-9._-]*$' || true; } \
            | printable | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
        ODD_HINT=""
        if [ -n "$ODD_FOLDERS" ]; then
            ODD_HINT=" $ODD_FOLDERS: not a valid change name, so /sdd:archive-pr can't archive it; rename or remove it by hand."
        fi
        if [ "$BASE_IS_DEFAULT" -eq 1 ]; then
            echo "error: origin/$BASE, the default branch, has active spec change(s): $ACTIVE_CHANGES. The sdd flow archives them before new work: run /sdd:archive-pr, then start again.$ODD_HINT If /sdd:archive-pr rejects a change name, rename or remove that folder by hand." >&2
            exit 1
        fi
        if [ -n "$DEFAULT_BRANCH" ]; then
            add_note "sdd: note: origin/$BASE has active spec change(s): $ACTIVE_CHANGES. Allowed, because it is not the default branch ($DEFAULT_BRANCH): a branch off a feature branch may carry its change."
        else
            add_note "sdd: note: origin/$BASE has active spec change(s): $ACTIVE_CHANGES. Allowed, because origin didn't say which branch is its default; if $BASE is the default branch, archive them with /sdd:archive-pr first."
        fi
    fi

    # The repository's session-start.sh is code from the base branch, and start-work runs
    # without a permission prompt. Offer to run it only from origin's default branch: the
    # branch the repository treats as its baseline. From any other branch, or when origin
    # doesn't say which branch that is, the user runs it once they have read that branch.
    SETUP_MODE="$(base_entry scripts/sdd/session-start.sh | awk '{ print $1 }')"
    case "$SETUP_MODE" in
        100644 | 100755)
            if [ "$BASE_IS_DEFAULT" -eq 1 ]; then
                SDD_SETUP=1
            elif [ -n "$DEFAULT_BRANCH" ]; then
                add_note "sdd: note: the setup script (scripts/sdd/session-start.sh) is left to you, because origin/$BASE is not the default branch: read that branch, then run \`bash scripts/sdd/session-start.sh\` in the new checkout to install the OpenSpec CLI and the /opsx:* commands. The repository's SessionStart hook also runs it when Claude Code starts in that checkout."
            else
                add_note "sdd: note: the setup script (scripts/sdd/session-start.sh) is left to you, because origin didn't say which branch is its default: once you trust origin/$BASE, run \`bash scripts/sdd/session-start.sh\` in the new checkout. The repository's SessionStart hook also runs it when Claude Code starts in that checkout."
            fi
            ;;
        *)
            add_note "sdd: warning: origin/$BASE has no scripts/sdd/session-start.sh (or not as a regular file), so the OpenSpec CLI and the /opsx:* commands can't be set up; the repository's sdd setup is incomplete."
            ;;
    esac
fi

# Spec-driven status lines, printed once the branch exists, right before BRANCH=.
sdd_status() {
    if [ -n "$SDD_NOTES" ]; then printf '%s' "$SDD_NOTES"; fi
    if [ "$SDD_SETUP" -eq 1 ]; then echo "SDD_SETUP=run"; fi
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
    if [ "$SDD" -eq 1 ]; then sdd_status; fi
    echo "BRANCH=$BRANCH"
    echo "WORKTREE_PATH=$WT_PATH"
else
    # In-place: branch directly off origin/<base> so we don't depend on local <base> being current.
    git checkout -b "$BRANCH" "$BASE_REF" >&2
    if [ "$SDD" -eq 1 ]; then sdd_status; fi
    echo "BRANCH=$BRANCH"
fi
