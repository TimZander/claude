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
# item exists), the branch is named branches/<slug>.
#
# Spec-driven repositories (the base branch has .claude/sdd-workflow.md, which the sdd plugin
# installs): the script refuses to start from the repository's default branch while it holds
# an active OpenSpec change (a folder in openspec/changes/ other than archive/), because the
# sdd flow archives those first. From any other base the active changes are reported, not
# refused: a branch off a feature branch may carry its change.
#
# The new checkout then needs the pinned OpenSpec CLI and its /opsx:* commands, which are
# gitignored. The repository's own scripts/sdd/setup.sh (session-start.sh before sdd 0.5.2)
# installs them, and that can
# take minutes (npm ci), so it is a second call, made inside the new checkout once this one
# has reported the branch: `start-work.sh --sdd-setup`.
#
# The default branch is what origin reports (`git ls-remote --symref origin HEAD`), else,
# only when origin can't be asked or names no branch, the clone's refs/remotes/origin/HEAD,
# else main. A reported name that isn't a plain branch name (letters, digits, ".", "_", "/",
# "-", starting with a letter or digit) gives main, unless it is the --base given. Origin is
# asked with credential and askpass prompts turned off, SSH in batch mode unless you set up
# your own ssh command or variant, and a 20 second limit where `timeout` works. When the
# default branch is a guess rather than origin's answer, a `sdd: note:` says so.
#
# On success, the last lines of stdout are:
#   sdd: note: ...           (spec-driven only: a guessed default branch, then active
#                             changes on a non-default base)
#   SDD=spec-driven          (spec-driven only)
#   BRANCH=<branch>
#   WORKTREE_PATH=<path>     (only in worktree mode)
#
# --sdd-setup runs the checkout's scripts/sdd/setup.sh (or session-start.sh) only when the checkout is
# exactly the default branch's tip, with no local changes or untracked files: that script is
# repository code, and start-work runs without a permission prompt. A worktree is inside the
# main checkout, whose branch can be anything, so it also runs nothing when a folder above has
# a package.json with `workspaces` (npm may then use that folder's package.json, lock file and
# .npmrc) or, up to the top of that checkout, a version manager's file that isn't the default
# branch's (it may choose which node runs). Otherwise it prints a
# `sdd: note:` leaving setup to the user. It prints only `sdd:` lines on stdout (printable
# ASCII); the script's other output, its stderr included, goes to stderr marked
# `sdd-setup| `. A failing setup script is a `sdd: warning:` line, not an error.
#
# Exit codes: 2 for an argument problem (a missing or invalid value, an unknown
# argument, a --base that is not a plain branch name, --sdd-setup with other arguments);
# any other non-zero code when it refuses or fails later (dirty working tree, branch already
# exists locally or on origin, worktree path already exists, an active spec change on the
# default branch, fetch failure, --sdd-setup outside a spec-driven checkout, or a git error).

set -euo pipefail

ID=""
SLUG=""
BASE="main"
USE_WORKTREE=1
SETUP_ONLY=0

usage() {
    cat >&2 <<USAGE
usage: $0 --slug <kebab-case-slug> [--id <number>] [--base <branch>] [--no-worktree]
       $0 --sdd-setup

Creates branches/<id>-<slug> (or branches/<slug> if --id is omitted) from clean
origin/<base>. Worktree at .claude/worktrees/<id>-<slug>/ by default; --no-worktree
creates the branch in the current checkout instead. --sdd-setup prepares the current
checkout of a spec-driven repository with its scripts/sdd/setup.sh.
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
        --sdd-setup) SETUP_ONLY=1; shift;;
        -h|--help) usage; exit 0;;
        *) echo "unknown arg: $1" >&2; usage; exit 2;;
    esac
done

# The --base check: not an option ("-"), not a forced refspec ("+"), and a name git accepts.
# Looser than reported_branch_name below, because the user typed it.
valid_branch_name() {
    case "$1" in
        -* | +*) return 1 ;;
        *) git check-ref-format "refs/heads/$1" ;;
    esac
}

# Keeps only printable ASCII and newlines, so repository text (folder names, the setup
# script's output) can't carry terminal escapes, carriage returns or look-alike characters.
printable() { LC_ALL=C tr -cd '\n\040-\176'; }

# Lines on stdin as one printable, comma-separated list.
joined() { printable | awk 'NR > 1 { printf ", " } { printf "%s", $0 }'; }

# reported_branch_name and ask_origin_head are kept identical to the sdd plugin's
# scripts/sdd-default-branch.sh; both test suites compare them.
#
# A branch name origin or the clone reports, safe in a git argument, a message or a shell
# command an agent copies: letters, digits, ".", "_", "/" and "-", starting with a letter or
# digit, and one `git check-ref-format` accepts (which refuses "..", "//", a trailing "/" and
# ".lock"). check-ref-format alone accepts "$(id)", ";id" and "a|b".
reported_branch_name() {
    local LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || return 1
    git check-ref-format "refs/heads/$1"
}

# `git ls-remote --symref origin HEAD`, asked so that git itself can't prompt: no terminal
# prompt, no askpass program (GIT_ASKPASS set empty also skips core.askPass and
# SSH_ASKPASS), Git Credential Manager told not to interact. SSH runs in batch mode with a
# connect timeout, unless the user chose their own ssh (GIT_SSH_COMMAND, GIT_SSH,
# GIT_SSH_VARIANT, core.sshCommand or ssh.variant), which is left as it is and may still
# prompt. Given up after 20 seconds where a working `timeout` exists (not stock macOS);
# without one, only a stalled HTTP transfer is cut off. Nothing is exported, so later git
# calls keep the user's settings.
ask_origin_head() {
    local -a run=(env GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS=)
    if [ -z "${GIT_SSH_COMMAND:-}${GIT_SSH:-}${GIT_SSH_VARIANT:-}" ] \
        && [ -z "$(git config --get core.sshCommand || true)$(git config --get ssh.variant || true)" ]; then
        run+=("GIT_SSH_COMMAND=ssh -o BatchMode=yes -o ConnectTimeout=15")
    fi
    if timeout 1 true >/dev/null 2>&1; then
        run+=(timeout 20)
    fi
    "${run[@]}" git -c credential.interactive=never -c http.lowSpeedLimit=1 -c http.lowSpeedTime=15 \
        ls-remote --symref origin HEAD 2>/dev/null
}

# The repository's default branch, as three lines: the branch, where it came from
# (origin|clone|fallback) and why origin's answer wasn't used
# (none|no-origin|unreachable|no-symref|invalid-name). What origin reports now; only when
# origin names no branch, the clone's refs/remotes/origin/HEAD (set at clone time, so
# possibly stale); else main. A reported name that isn't a plain branch name gives main,
# unless it is exactly $1 (the --base already checked by valid_branch_name): then the user
# named the real default branch and it must still count as the default.
default_branch() {
    local answer ref reason=none
    if ! git remote get-url origin >/dev/null 2>&1; then
        reason=no-origin
    elif ! answer="$(ask_origin_head)"; then
        reason=unreachable
    else
        ref="$(printf '%s\n' "$answer" \
            | sed -n 's#^ref: refs/heads/\([^[:space:]]*\)[[:space:]][[:space:]]*HEAD$#\1#p' | sed -n '1p')"
        if [ -z "$ref" ]; then
            reason=no-symref
        elif reported_branch_name "$ref" || [ "$ref" = "${1:-}" ]; then
            printf '%s\norigin\nnone\n' "$ref"
            return
        else
            printf 'main\nfallback\ninvalid-name\n'
            return
        fi
    fi
    ref="$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
    case "$ref" in
        refs/remotes/origin/*) ref="${ref#refs/remotes/origin/}" ;;
        *) ref="" ;;
    esac
    if [ -n "$ref" ] && { reported_branch_name "$ref" || [ "$ref" = "${1:-}" ]; }; then
        printf '%s\nclone\n%s\n' "$ref" "$reason"
    else
        printf 'main\nfallback\n%s\n' "$reason"
    fi
}

# Sets DEFAULT_BRANCH, and DEFAULT_GUESS: empty when origin named the default branch,
# otherwise a sentence saying it is a guess and why, for the notes and errors that name it.
read_default_branch() {
    local source reason why
    { read -r DEFAULT_BRANCH; read -r source; read -r reason; } <<<"$(default_branch "${1:-}")"
    DEFAULT_GUESS=""
    if [ "$source" = origin ]; then
        return
    fi
    case "$reason" in
        no-origin) why="there is no remote named origin" ;;
        unreachable) why="origin couldn't be asked without a prompt" ;;
        no-symref) why="origin named no branch" ;;
        invalid-name) why="origin named a branch that isn't a plain branch name (letters, digits, '.', '_', '/', '-')" ;;
        *) why="origin's answer couldn't be used" ;;
    esac
    if [ "$source" = clone ]; then
        DEFAULT_GUESS="$DEFAULT_BRANCH is taken as the default branch from this clone's origin/HEAD, which can be out of date, because $why."
    else
        DEFAULT_GUESS="$DEFAULT_BRANCH is assumed to be the default branch, because $why."
    fi
}

# Does this package.json have `workspaces`? Prints "has workspaces", also for one that can't be
# parsed and holds the word, "can't be read", or nothing. node runs only when the text calls for
# it, and from /, where no version manager's file of the checkout can choose it.
workspaces_problem() {
    local rc=0
    LC_ALL=C grep -q -e workspaces -e '\\u' "$1" 2>/dev/null || rc=$?
    if [ "$rc" -eq 1 ]; then
        return
    fi
    if [ "$rc" -ne 0 ]; then
        echo "can't be read"
        return
    fi
    # Exits 0 only when it is sure there are none; without node, assume there are.
    if ! ( cd / && node -e '
        const text = require("fs").readFileSync(process.argv[1], "utf8")
        let has
        try { has = JSON.parse(text.replace(/^\ufeff/, ""))?.workspaces !== undefined } catch { has = text.includes("workspaces") }
        process.exit(has ? 1 : 0)' "$1" ) >/dev/null 2>&1 </dev/null; then
        echo "has workspaces"
    fi
}

# Every path under $1 that isn't itself a folder; $1 itself when it isn't one. Follows no link.
files_under() {
    local entry
    if [ -d "$1" ] && [ ! -L "$1" ]; then
        for entry in "$1"/*; do files_under "$entry"; done
    else
        printf '%s\n' "$1"
    fi
}

# The files in folder $1 with which asdf, mise, proto, nodenv or Volta chooses a node, as
# paths from it. A subshell, for its shell options and directory.
node_choosers() (
    shopt -s nullglob dotglob nocasematch
    names='^(\.tool-versions|\.?mise(\..+)?\.toml|\.?mise|\.rtx\.toml|\.node-version|\.nvmrc|\.prototools|\.volta)$'
    config_names='^\.config/mise(\..+)?(\.toml)?$'
    cd "$1/" 2>/dev/null || exit 0
    for entry in * .config/*; do
        if [[ "$entry" =~ $names || "$entry" =~ $config_names ]]; then
            files_under "$entry"
        fi
    done
)

# Is file $2 of the checkout at $1 the one commit $3 holds, Windows line endings aside? It
# compares the bytes on disk: git can be told to ignore a change.
same_as_commit() {
    local file="$1/$2" id
    id="$(git ls-tree --full-tree "$3" -- "$2" | awk '{ print $3 }')"
    if [ -z "$id" ] || [ ! -f "$file" ] || [ -L "$file" ]; then
        return 1
    fi
    [ "$(git hash-object --no-filters -- "$file")" = "$id" ] \
        || [ "$(sed $'s/\r$//' "$file" | git hash-object --stdin)" = "$id" ]
}

# The git directory that the checkout at $1 shares with its worktrees; nothing outside one.
common_git_dir() (
    cd "$1/" 2>/dev/null && dir="$(git rev-parse --git-common-dir 2>/dev/null)" && CDPATH='' cd "$dir" && pwd -P
)

# Prints why a folder above the checkout at $1 could change what its setup runs, and what to do
# about it; nothing when none could. $2 is the default branch's tip, $3 its name and $4 the
# setup script. The same rule as checkAbove in the sdd plugin's sdd-setup-check.mjs (0.5.16).
problem_above() {
    local folder="$1" tip="$2" own problem above name passed=()
    own="$(common_git_dir "$1")"
    while [[ "$folder" == */* ]]; do
        folder="${folder%/*}"
        if [ -e "$folder/package.json" ] || [ -L "$folder/package.json" ]; then
            problem="$(workspaces_problem "$folder/package.json")"
            if [ -n "$problem" ]; then
                echo "$folder/package.json, in a folder above this checkout, $problem, so npm may use that folder's package.json, lock file and .npmrc instead of this checkout's, and empty its node_modules. Running \`bash $4\` here would do the same: first switch that folder to a branch whose package.json has no workspaces, or make the worktree outside that folder."
                return
            fi
        fi
        passed+=("$folder")
        # Only this repository's checkouts: a version manager's file further up is the user's own.
        if [ ! -e "$folder/.git" ] || [ "$(common_git_dir "$folder")" != "$own" ]; then
            continue
        fi
        for above in "${passed[@]}"; do
            while IFS= read -r name; do
                if [ "$above" != "$folder" ] || ! same_as_commit "$folder" "$name" "$tip"; then
                    echo "$above/$name, in a folder above this checkout, isn't the default branch's, and may choose which node runs. Once you have checked it, or switched that folder to origin/$3, run \`bash $4\` here."
                    return
                fi
            done < <(node_choosers "$above")
        done
        passed=()
    done
}

# --sdd-setup: prepare the current checkout with its own scripts/sdd/setup.sh (session-start.sh
# in a repository set up before sdd 0.5.2). That
# is repository code run without a permission prompt, so it runs only when the checkout is
# exactly the default branch's tip (a branch start-work just created from it) with nothing
# changed or added, and no folder above changes what npm or node runs (problem_above): what
# runs is then what the default branch holds. Anything else is a note
# leaving setup to the user. Only `sdd:` lines reach stdout; the script's other output goes
# to stderr marked `sdd-setup| `, to keep the handoff to the script's status lines.
run_sdd_setup() {
    local root mode default tip above out rc=0 script=""
    if ! root="$(git rev-parse --show-toplevel 2>/dev/null)" || [ ! -f "$root/.claude/sdd-workflow.md" ]; then
        echo "error: --sdd-setup must run inside a checkout of a spec-driven repository (one with .claude/sdd-workflow.md)" >&2
        exit 1
    fi
    cd "$root"
    # setup.sh since sdd 0.5.2; session-start.sh in a repository set up by an earlier sdd.
    for candidate in scripts/sdd/setup.sh scripts/sdd/session-start.sh; do
        mode="$(git ls-files -s -- "$candidate" | awk '{ print $1 }')"
        case "$mode" in
            100644 | 100755) script="$candidate"; break ;;
        esac
    done
    if [ -z "$script" ]; then
        echo "sdd: warning: scripts/sdd/setup.sh isn't committed here as a regular file, so the OpenSpec CLI and the /opsx:* commands can't be set up; the repository's sdd setup is incomplete."
        return
    fi
    read_default_branch
    default="$DEFAULT_BRANCH"
    # Running repository code needs the real default branch, not a guess at it.
    if [ -n "$DEFAULT_GUESS" ]; then
        echo "sdd: note: setup is left to you, because the default branch isn't known for sure: $DEFAULT_GUESS Once you have checked that this checkout is the default branch's tip, run \`bash $script\` here to install the OpenSpec CLI and the /opsx:* commands."
        return
    fi
    tip="$(git rev-parse --verify --quiet "refs/remotes/origin/$default^{commit}" || true)"
    if [ -z "$tip" ] || [ "$(git rev-parse HEAD)" != "$tip" ]; then
        echo "sdd: note: setup is left to you, because this checkout isn't at the tip of origin/$default, the default branch, so its $script may be code nobody has reviewed. Once you have read this branch, run \`bash $script\` here to install the OpenSpec CLI and the /opsx:* commands."
        return
    fi
    if [ -n "$(git status --porcelain)" ]; then
        echo "sdd: note: setup is left to you, because this checkout has local changes or untracked files, so what would run isn't exactly origin/$default. Once you have checked them, run \`bash $script\` here."
        return
    fi
    above="$(problem_above "$root" "$tip" "$default" "$script")"
    if [ -n "$above" ]; then
        printf 'sdd: note: setup is left to you, because %s\n' "$above" | printable
        return
    fi
    echo "sdd: preparing this checkout ($script; npm ci may take a few minutes)..." >&2
    out="$(bash "$script" "$root" 2>&1 </dev/null)" || rc=$?
    out="$(printf '%s\n' "$out" | printable)"
    printf '%s\n' "$out" | { grep -v -e '^sdd: ' -e '^$' || true; } | sed 's/^/sdd-setup| /' >&2
    printf '%s\n' "$out" | { grep '^sdd: ' || true; }
    # The sdd template always exits 0 and reports problems as `sdd: warning:` lines; this
    # covers a repository's own version that doesn't.
    if [ "$rc" -ne 0 ]; then
        echo "sdd: warning: $script exited with status $rc, so the OpenSpec CLI and the /opsx:* commands may be missing; run \`bash $script\` to see why."
    fi
}

if [ "$SETUP_ONLY" -eq 1 ]; then
    if [ -n "$SLUG$ID" ] || [ "$BASE" != "main" ] || [ "$USE_WORKTREE" -eq 0 ]; then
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
# expands "@{-1}" to the previously checked-out branch. (An empty value never reaches
# here: require_value rejects it.)
if ! valid_branch_name "$BASE"; then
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

# Spec-driven repositories: read the base branch itself, not the working tree, since the new
# branch starts from it. Paths go to git as their own argument, never as "<rev>:<path>": Git
# Bash rewrites an argument like "refs/...:.claude/x" as a Windows path list
# ("refs\...;.claude\x"), so that form silently finds nothing there.
SDD=0
SDD_NOTE=""
DEFAULT_NOTE=""
if [ -n "$(git ls-tree --full-tree --name-only "$BASE_REF" -- .claude/sdd-workflow.md 2>/dev/null || true)" ]; then
    SDD=1
    read_default_branch "$BASE"
    if [ -n "$DEFAULT_GUESS" ]; then
        DEFAULT_NOTE="sdd: note: $DEFAULT_GUESS"
    fi

    # An active change is any folder in openspec/changes/ other than archive/, as the sdd
    # flow's "Start clean" step says; dot-folders are left out, as the `*/` glob in the
    # repository's scripts/sdd/sdd-archive.sh leaves them out. git quotes a name with unusual
    # characters, quote marks included ("openspec/changes/caf\303\251"), so the prefix is
    # stripped either way and such a name stays quoted.
    CHANGE_FOLDERS="$( { git -c core.quotePath=true ls-tree -d --name-only --full-tree "$BASE_REF" -- openspec/changes/ 2>/dev/null || true; } \
        | sed -e 's#^"openspec/changes/#"#' -e 's#^openspec/changes/##' \
        | { grep -v -e '^archive$' -e '^\.' -e '^"\.' || true; } | LC_ALL=C sort)"
    if [ -n "$CHANGE_FOLDERS" ]; then
        # sdd-archive.sh refuses a name that breaks its change-name rule (this is its default
        # rule; a repository can make it stricter), and /sdd:archive-pr can't archive it.
        name_rule='^[A-Za-z0-9][A-Za-z0-9._-]*$'
        ACTIVE="$(printf '%s\n' "$CHANGE_FOLDERS" | joined)"
        ARCHIVABLE="$(printf '%s\n' "$CHANGE_FOLDERS" | { LC_ALL=C grep -E "$name_rule" || true; } | joined)"
        UNARCHIVABLE="$(printf '%s\n' "$CHANGE_FOLDERS" | { LC_ALL=C grep -vE "$name_rule" || true; } | joined)"
        FIX_BY_HAND=""
        if [ -n "$UNARCHIVABLE" ]; then
            FIX_BY_HAND=" /sdd:archive-pr can't archive a folder whose name breaks sdd's change-name rule; rename or remove these by hand: $UNARCHIVABLE."
        fi
        if [ "$BASE" = "$DEFAULT_BRANCH" ]; then
            ARCHIVE_STEP=""
            if [ -n "$ARCHIVABLE" ]; then
                ARCHIVE_STEP=" The sdd flow archives them before new work: run /sdd:archive-pr, then start again."
            fi
            GUESSED=""
            if [ -n "$DEFAULT_GUESS" ]; then
                GUESSED=" ($DEFAULT_GUESS)"
            fi
            echo "error: origin/$BASE, the default branch$GUESSED, has active spec change(s): $ACTIVE.$ARCHIVE_STEP$FIX_BY_HAND" >&2
            exit 1
        fi
        SDD_NOTE="sdd: note: origin/$BASE has active spec change(s): $ACTIVE. Allowed, because it is not the default branch ($DEFAULT_BRANCH): a branch off a feature branch may carry its change.$FIX_BY_HAND"
    fi
fi

# Spec-driven status lines, printed once the branch exists, right before BRANCH=.
sdd_status() {
    if [ -n "$DEFAULT_NOTE" ]; then printf '%s\n' "$DEFAULT_NOTE"; fi
    if [ -n "$SDD_NOTE" ]; then printf '%s\n' "$SDD_NOTE"; fi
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
