#!/usr/bin/env bash
#
# Bookkeeping for /handoff and /pickup: resume notes in docs/handoffs/, local to the
# machine unless a note has to outlive it, and deleted once picked up, so they never reach
# the base branch. The commands decide what to write; this script does the file and git
# work, so it behaves the same on every run.
#
# Every subcommand works on one checkout: the one around the current directory, or with `-C <dir>`
# the one whose root is <dir>, such as another worktree. Note paths are relative to its root. In
# what is left of a worktree without its .git, or an emptied submodule, git answers for whatever
# checkout is around it, and `drop` would delete that one's note. So without `-C` it refuses to
# run in a subdirectory where the checkout tracks no file.
#
#   bash handoff.sh state  [-C <dir>]
#       Facts for a note's "Current state", one `key: value` line each: branch, upstream,
#       ahead/behind, uncommitted files, stashes, other worktrees, and `cloud: yes|no`
#       (a cloud session, whose container is thrown away after a period of inactivity).
#
#   bash handoff.sh new    [-C <dir>]
#       Keeps notes local: adds docs/handoffs/ to the repository's .git/info/exclude, an
#       ignore list that is never committed. Prints the path for a new note:
#       docs/handoffs/<today>.md, or <today>-2.md, -3.md, ... if that one exists.
#
#   bash handoff.sh open   [-C <dir>]
#       Lists the notes waiting to be picked up, newest first: `<note>\t<next action>` per
#       line, the next action being the first line under the note's "## Next action".
#       A note is open as long as its file exists. Prints nothing when there is none.
#
#   bash handoff.sh find   [-C <dir>] [<note>]
#       The notes /pickup chooses from, one `<place>\t<branch>\t<note>\t<kind>\t<next action>`
#       line each: this checkout's (place `here`), then those in the repository's other worktrees
#       on this machine (place: the worktree's folder), each newest first; and when this checkout
#       has none, those on origin's branches (place `remote`), after a fetch.
#       The kind is `local`, or `committed <blob>`: every branch cut from a committed note's has
#       a copy, and equal blobs are copies of one note. A committed note changed since is
#       `edited`. Branch and kind are `?` in a folder that git no longer takes for a checkout.
#       With <note>, only that one: a file name or path looks in all those places, a full path in
#       its own worktree. Fails when there is no such note.
#       Says on stderr what it couldn't search, including the branches that a single-branch or
#       shallow clone doesn't fetch. It doesn't notice a worktree whose folder isn't
#       there: deleted, or registered by another system's git (C:/... seen from WSL). Without
#       <note> it lists, like `open` and `remote`, only date names (<date>.md, <date>-<n>.md).
#       Read-only, but for the fetch.
#
#   bash handoff.sh remote [-C <dir>]
#       Notes on other branches: fetches origin and prints `<branch>\t<note>\t<next action>`
#       per note committed on a remote branch. For a handoff committed in another session,
#       which lives on its work branch. Says on stderr when the clone fetches only some branches.
#
#   bash handoff.sh commit [-C <dir>] <note>
#       Commits only the note, and pushes the current branch, so the note outlives the
#       machine. Refuses on main or master, never forces, and leaves every other change
#       uncommitted. `drop` takes the note back out once it is picked up.
#
#   bash handoff.sh relay  [-C <dir>] <note>
#       Preflight for /handoff:relay, which moves the work to a new cloud session and archives
#       this one. Refuses (exit 1, each reason on stderr) unless this is a cloud session, on a
#       work branch that tracks origin/<the same name>, with the note committed, nothing
#       uncommitted, and nothing unpushed or unpulled after a fresh fetch: a new session starts
#       from a fresh clone of origin/<branch>, and archiving this one throws away its
#       container. Then prints `key: value` lines for create_session: source_url, branch, head,
#       shallow, prompt, and `left behind: <count>` with what the clone won't have, one
#       indented `kind: item` line each (untracked, ignored, stash, branch with commits on no
#       remote, worktree with its uncommitted and unpushed counts), the first 20 shown.
#
#   bash handoff.sh allowed [-C <dir>] <command>
#       Whether /pickup may run one of a note's "Recreate the environment" commands without
#       asking. Prints `allowed` when the repository's .claude/settings.json on its default
#       branch (fetched from origin, not the work branch, which the note's author could also
#       have written) has a `Bash(...)` allow rule for the whole command: an exact match, or a
#       `Bash(<prefix>:*)` / `Bash(<prefix> *)` rule the command starts with, with no option
#       (a word starting with `-`) in the part the wildcard matched, and no deny rule matches
#       it. Prints `ask` otherwise, and always for a command holding shell syntax
#       (`;`, `&`, `|`, `$`, backquotes, redirection, quotes, newlines), which a prefix rule
#       can't vouch for. Exit 0 either way.
#
#   bash handoff.sh drop   [-C <dir>] <note>
#       Deletes a note that has been picked up or replaced. If it was committed, also commits
#       the deletion (that path alone), so the note doesn't reach the base branch with the
#       work, and pushes it when the note was on the upstream, so `remote` can't find it
#       again. On main or master it stages the deletion for the next work branch's first
#       commit instead.
#
# Exit status: 0 done, 1 failure (reported on stderr), 2 usage error.

set -euo pipefail

DIR_REL="docs/handoffs"
NOTE_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}(-[0-9]+)?\.md$'

usage() {
    sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
}

die() {
    echo "handoff: $*" >&2
    exit 1
}

[ $# -ge 1 ] || usage
cmd="$1"
shift
dir=""
if [ "${1:-}" = "-C" ]; then
    [ $# -ge 2 ] || usage
    dir="$2"
    [ -n "$dir" ] || die "-C needs a folder"
    shift 2
fi
start="$PWD"
root="$(git -C "${dir:-.}" rev-parse --show-toplevel 2>/dev/null)" || die "${dir:-.} is not inside a git repository"
# -ef (the same folder) is built in: it starts no process, which Git Bash does slowly.
if [ -n "$dir" ]; then
    [ "$dir" -ef "$root" ] || die "$dir is not the root of a git checkout (git takes it for part of $root)"
elif ! [ . -ef "$root" ]; then
    # `./` is the folder of an emptied submodule itself.
    case "$(git ls-files 2>/dev/null | head -n 1)" in
        ""|./) die "$start holds no file that the checkout around it ($root) tracks, so it may be left over from a worktree; if you do mean that checkout, name it with -C" ;;
    esac
fi
cd "$root"

# Keep docs/handoffs/ out of `git status` and out of commits, without touching any committed
# file: .git/info/exclude is local to this clone.
ensure_excluded() {
    local exclude
    exclude="$(git rev-parse --git-path info/exclude)"
    mkdir -p "$(dirname "$exclude")"
    grep -qxF "/$DIR_REL/" "$exclude" 2>/dev/null || echo "/$DIR_REL/" >> "$exclude"
}

# Note file names read from stdin, newest first: by date, then by the -N suffix (none counts
# as 1).
newest_first() {
    { grep -E "$NOTE_RE" || true; } \
        | awk '{ n = substr($0, 11); sub(/\.md$/, "", n); n = (n == "" ? 1 : substr(n, 2) + 0);
                 printf "%s %06d\t%s\n", substr($0, 1, 10), n, $0 }' \
        | sort -r | cut -f 2-
}

# The first line under a note's "## Next action", read from stdin, cut to 120 characters.
next_action() {
    local line
    line="$(awk '{ sub(/\r$/, "") } /^## / { if (f) exit; f = ($0 ~ /^## Next action/); next } f && NF { print; exit }' \
        | tr '\t' ' ' | cut -c 1-120)"
    printf '%s' "${line:-(no next action)}"
}

# A note path relative to the repo root, under docs/handoffs/.
note_rel() {
    local n="${1#./}"
    case "$n" in
        "$DIR_REL"/*.md) ;;
        *) die "a note must be a .md file in $DIR_REL/: $1" ;;
    esac
    case "$n" in *'|'*|*' '*|*..*|*$'\t'*) die "a note path can't contain spaces, tabs, | or ..: $1" ;; esac
    # git would take these for wildcards, and drop every note they match.
    case "$n" in *'*'*|*'?'*|*'['*) die "a note path can't contain *, ? or [: $1" ;; esac
    printf '%s' "$n"
}

# True in a cloud session, whose container is thrown away after a period of inactivity.
in_cloud() {
    [ "${CLAUDE_CODE_REMOTE:-}" = "true" ]
}

# The upstream of a ref (`origin/work`); fails when it has none.
upstream_of() {
    git rev-parse --abbrev-ref --symbolic-full-name "$1@{upstream}" 2>/dev/null
}

# `<behind> <ahead>` of HEAD against an upstream, or `? ?` when git can't tell.
ahead_behind() {
    git rev-list --left-right --count "$1...HEAD" 2>/dev/null | tr -s '\t ' '  ' || echo "? ?"
}

# The paths of the repository's other worktrees: every one but this checkout, which needn't be
# the first `git worktree list` shows (relay can run from a linked worktree), and never a bare
# repository's own entry, which has no checkout. For a main checkout with a separate git directory
# (a submodule's, say) git lists that directory instead; it isn't another worktree of itself.
other_worktrees() {
    local wt own
    own="$(git rev-parse --git-dir)"
    git worktree list --porcelain \
        | awk '/^worktree / { p = substr($0, 10) } /^bare$/ { p = "" }
               /^$/ { if (p != "") print p; p = "" } END { if (p != "") print p }' \
        | while IFS= read -r wt; do
            [ "$wt" -ef . ] || [ "$wt" -ef "$own" ] || printf '%s\n' "$wt"
        done
}

# A worktree's short HEAD, or `?` when its directory is gone or no longer a checkout (git would
# otherwise answer for whatever repository encloses it).
wt_sha() {
    if [ -e "$1/.git" ]; then git -C "$1" rev-parse --short HEAD 2>/dev/null || echo "?"; else echo "?"; fi
}

# A checkout's branch, or `(detached at <sha>)`.
branch_of() {
    git -C "$1" symbolic-ref --quiet --short HEAD 2>/dev/null \
        || echo "(detached at $(git -C "$1" rev-parse --short HEAD 2>/dev/null || echo none))"
}

# Whether the checkout at $1 may have notes, or with $2 that one. Starts no process, so that the
# many worktrees without any cost nothing.
has_notes() {
    local f
    if [ -n "$2" ]; then [ -f "$1/$DIR_REL/$2" ]; return; fi
    for f in "$1/$DIR_REL"/[0-9]*.md; do
        [ ! -f "$f" ] || return 0
    done
    return 1
}

# The file names of the notes in the checkout at $1, newest first; with $2, only that one.
note_names() {
    local f
    if [ -n "$2" ]; then echo "$2"; return 0; fi
    ls -1 "$1/$DIR_REL" | newest_first | while IFS= read -r f; do
        [ ! -f "$1/$DIR_REL/$f" ] || echo "$f"
    done
}

# The kind of the note with file name $2: `committed <blob>` when it is in $1, the output of
# `git ls-tree <commit> docs/handoffs/`, or `local`.
kind_of() {
    local before="${1%%$'\t'"$DIR_REL/$2"$'\n'*}"
    if [ "$before" = "$1" ]; then printf local; else printf 'committed %.7s' "${before##* }"; fi
}

# `find`'s lines for the checkout at $2, shown as $1; with $3, only for the note of that name.
checkout_rows() {
    local found common tree="" branch="?" kind blob f
    if ! has_notes "$2" "$3"; then
        if [ -d "$2" ] && [ ! -e "$2/.git" ]; then
            echo "handoff: not searched for notes: $2 is not a checkout" >&2
        fi
        return 0
    fi
    # For a folder that isn't a checkout git fails, or answers for the one around it.
    if found="$(git -C "$2" rev-parse --show-toplevel --git-common-dir 2>/dev/null)" \
        && [ "${found%%$'\n'*}" -ef "$2" ]; then
        common="${found#*$'\n'}"
        case "$common" in /*|[A-Za-z]:*) ;; *) common="$2/$common" ;; esac
        # An unrelated repository has taken over the folder: not this repository's notes.
        [ "$common" -ef "$(git rev-parse --git-common-dir)" ] || return 0
        branch="$(branch_of "$2")"
        tree="$(git -C "$2" ls-tree HEAD "$DIR_REL/" 2>/dev/null || true)"$'\n'
    fi
    note_names "$2" "$3" | while IFS= read -r f; do
        kind="?"
        [ "$branch" = "?" ] || kind="$(kind_of "$tree" "$f")"
        case "$kind" in
            committed*)
                blob="$(git -C "$2" hash-object -- "$DIR_REL/$f" 2>/dev/null || true)"
                [ "$kind" = "committed ${blob:0:7}" ] || kind=edited ;;
        esac
        printf '%s\t%s\t%s/%s\t%s\t%s\n' "$1" "$branch" "$DIR_REL" "$f" "$kind" "$(next_action < "$2/$DIR_REL/$f")"
    done
}

# Fetches origin. Says so when that doesn't cover all its branches, as in a single-branch clone.
fetch_origin() {
    git fetch -q origin 2>/dev/null || return 1
    git config --get-all remote.origin.fetch | grep -qE '^\+?refs/heads/\*:refs/remotes/origin/\*$' \
        || echo "handoff: this clone fetches only some of origin's branches; the others are not searched for notes" >&2
}

# The same for origin's branches, as last fetched; with $1, only for the note of that name.
remote_rows() {
    local ref tree f
    # One cat-file for all branches: most have no notes, and a process for each would be slow.
    git for-each-ref --format="%(refname):$DIR_REL %(refname)" refs/remotes/origin \
        | git cat-file --batch-check='%(objecttype) %(rest)' | sed -n 's/^tree //p' \
        | while IFS= read -r ref; do
            [ "$ref" != refs/remotes/origin/HEAD ] || continue
            tree="$(git ls-tree "$ref" "$DIR_REL/")"$'\n'
            printf '%s' "$tree" | sed "s#^.*\t$DIR_REL/##" \
                | if [ -n "$1" ]; then grep -xF -- "$1" || true; else newest_first; fi \
                | while IFS= read -r f; do
                    printf 'remote\t%s\t%s/%s\t%s\t%s\n' "${ref#refs/remotes/origin/}" "$DIR_REL" "$f" \
                        "$(kind_of "$tree" "$f")" "$(git show "$ref:$DIR_REL/$f" | next_action)"
                done
        done
}

# Copies stdin with a prefix on each line, up to 20 lines, then says how many more there were.
capped() {
    awk -v p="$1" 'NR <= 20 { print p $0 } END { if (NR > 20) printf "%s... and %d more\n", p, NR - 20 }'
}

cmd_state() {
    local upstream counts status worktrees wt
    echo "branch: $(branch_of .)"
    if upstream="$(upstream_of HEAD)"; then
        counts="$(ahead_behind "$upstream")"
        echo "upstream: $upstream"
        echo "behind: ${counts%% *}"
        echo "ahead: ${counts##* }"
    else
        echo "upstream: none (this branch exists only here)"
    fi
    status="$(git status --porcelain)"
    echo "uncommitted: $(printf '%s' "$status" | grep -c . || true)"
    [ -z "$status" ] || printf '%s\n' "$status" | capped "  "
    echo "stashes: $(git stash list | wc -l | tr -d ' ')"
    worktrees="$(other_worktrees)"
    echo "other worktrees: $(printf '%s' "$worktrees" | grep -c . || true)"
    [ -z "$worktrees" ] || printf '%s\n' "$worktrees" | while IFS= read -r wt; do
        echo "  $wt $(wt_sha "$wt")"
    done
    if in_cloud; then echo "cloud: yes"; else echo "cloud: no"; fi
}

cmd_new() {
    [ $# -eq 0 ] || usage
    ensure_excluded
    mkdir -p "$DIR_REL"
    local today path n=1
    today="$(date +%Y-%m-%d)"
    path="$DIR_REL/$today.md"
    while [ -e "$path" ]; do
        n=$((n + 1))
        path="$DIR_REL/$today-$n.md"
    done
    echo "$path"
}

cmd_open() {
    [ $# -eq 0 ] || usage
    checkout_rows here . "" 2>/dev/null | cut -f 3,5
}

cmd_find() {
    [ $# -le 1 ] || usage
    local arg="" folder="" name="" wt rows remote=""
    if [ $# -eq 1 ]; then
        arg="${1//\\//}"
        arg="${arg#./}"
        case "$arg" in
            "$DIR_REL"/*) ;;
            */"$DIR_REL"/*)
                folder="${arg%/"$DIR_REL"/*}"
                arg="$DIR_REL/${arg##*/"$DIR_REL"/}"
                case "$folder" in /*|[A-Za-z]:*) ;; *) folder="$start/$folder" ;; esac ;;
            */*) ;;
            *) arg="$DIR_REL/$arg" ;;
        esac
        arg="$(note_rel "$arg")"
        name="${arg#"$DIR_REL"/}"
    fi
    rows="$({ echo .; other_worktrees; } | while IFS= read -r wt; do
        [ -z "$folder" ] || [ "$wt" -ef "$folder" ] || continue
        if [ "$wt" = . ]; then checkout_rows here . "$name"; else checkout_rows "$wt" "$wt" "$name"; fi
    done)"
    [ -z "$rows" ] || printf '%s\n' "$rows"
    if [ -n "$folder" ]; then
        [ -n "$rows" ] || die "no such note in this repository's worktrees: $1"
        return 0
    fi
    case "$rows" in here$'\t'*) return 0 ;; esac
    if fetch_origin; then
        remote="$(remote_rows "$name")"
        [ -z "$remote" ] || printf '%s\n' "$remote"
    else
        echo "handoff: remote branches not searched: cannot fetch origin" >&2
    fi
    [ -z "$name" ] || [ -n "$rows$remote" ] || die "no note $arg in this repository's worktrees or on origin's branches"
}

cmd_remote() {
    [ $# -eq 0 ] || usage
    fetch_origin || die "cannot fetch origin"
    remote_rows "" | cut -f 2,3,5
}

cmd_commit() {
    [ $# -eq 1 ] || usage
    local note branch
    note="$(note_rel "$1")"
    [ -f "$note" ] || die "no such note: $note"
    branch="$(git symbolic-ref --quiet --short HEAD)" || die "not on a branch: check one out before committing a handoff"
    case "$branch" in
        main|master) die "won't commit a handoff on $branch; switch to the work branch" ;;
    esac
    # -f: the note is in .git/info/exclude so that nothing else commits it by accident.
    git add -f -- "$note"
    git commit -q -m "handoff: $(basename "$note" .md)" -- "$note" || die "nothing to commit"
    echo "committed $note on $branch"
    if upstream_of HEAD >/dev/null; then
        git push -q || die "push failed; the handoff is committed but only on this machine"
    else
        git push -q -u origin "$branch" || die "push failed; the handoff is committed but only on this machine"
    fi
    echo "pushed $branch"
}

# origin as a URL a new cloud session can clone: credentials stripped, an SSH remote turned
# into https, and the cloud session's git proxy for GitHub
# (http://local_proxy@127.0.0.1:<port>/git/<owner>/<repo>) turned back into the GitHub URL.
# Any other local server is left as it is.
clone_url() {
    printf '%s' "$1" | sed -E \
        -e 's#^http://local_proxy@127\.0\.0\.1(:[0-9]+)?/git/#https://github.com/#' \
        -e 's#^git@([^:]+):#https://\1/#' \
        -e 's#^ssh://([^@/]+@)?([^/:]+)(:[0-9]+)?/#https://\2/#' \
        -e 's#^(https?://)[^@/]+@#\1#' \
        -e 's#\.git$##'
}

cmd_relay() {
    [ $# -eq 1 ] || usage
    local note branch="" upstream counts origin dirty bad=0 report b n wt sha
    note="$(note_rel "$1")"
    refuse() { echo "handoff: relay: $*" >&2; bad=1; }
    in_cloud || refuse "not a cloud session; outside one, use /handoff, /clear and /pickup"
    if branch="$(git symbolic-ref --quiet --short HEAD)"; then
        case "$branch" in main|master) refuse "on $branch; the new session needs a work branch to continue on" ;; esac
    else
        branch=""
        refuse "not on a branch: check out the work branch first"
    fi
    git cat-file -e "HEAD:$note" 2>/dev/null || refuse "$note is not committed: run \`handoff.sh commit $note\` first"
    # The URL as configured, before any local insteadOf rewrite, which the new session won't have.
    origin="$(git config --get remote.origin.url)" || refuse "no origin remote to clone from"
    if [ -n "$branch" ] && upstream="$(upstream_of HEAD)"; then
        # The new session clones origin/<branch>, so that's the upstream that has to hold the work.
        if [ "$upstream" != "origin/$branch" ]; then
            refuse "$branch tracks $upstream, but the new session clones origin/$branch: push to origin/$branch and track it"
        elif [ "$bad" != 0 ]; then
            : # already refused: don't fetch for a run that fails anyway
        elif ! git fetch -q origin "$branch" 2>/dev/null; then
            refuse "cannot fetch origin/$branch to check it holds the work"
        else
            counts="$(ahead_behind "$upstream")"
            [ "${counts##* }" = 0 ] || refuse "${counts##* } commit(s) not pushed to $upstream"
            [ "${counts%% *}" = 0 ] || refuse "$upstream has ${counts%% *} commit(s) this checkout lacks: pull them, and update the note if they change it"
        fi
    elif [ -n "$branch" ]; then
        refuse "$branch has no upstream: push it first"
    fi
    dirty="$(git status --porcelain --untracked-files=no)"
    if [ -n "$dirty" ]; then
        refuse "uncommitted changes would be lost with this container:"
        printf '%s\n' "$dirty" | capped "  " >&2
    fi
    [ "$bad" = 0 ] || exit 1

    # What the fresh clone won't have, one `kind: item` per line.
    report="$(
        git ls-files --others --exclude-standard | sed 's/^/untracked: /'
        git ls-files --others --ignored --exclude-standard --directory | sed 's/^/ignored: /'
        git stash list | sed 's/^/stash: /'
        # Full ref names: a short name can come out as `heads/<name>` when a tag shares it.
        git for-each-ref --format='%(refname)' refs/heads | while IFS= read -r b; do
            [ "$b" != "refs/heads/$branch" ] || continue
            n="$(git rev-list --count "$b" --not --remotes --)"
            [ "$n" = 0 ] || echo "branch: ${b#refs/heads/} ($n commit(s) on no remote)"
        done
        other_worktrees | while IFS= read -r wt; do
            sha="$(wt_sha "$wt")"
            printf 'worktree: %s at %s' "$wt" "$sha"
            if [ "$sha" = "?" ]; then
                printf ', not a checkout any more'
            else
                n="$(git -C "$wt" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
                [ "$n" = 0 ] || printf ', %s uncommitted' "$n"
                n="$(git -C "$wt" rev-list --count HEAD --not --remotes -- 2>/dev/null || echo 0)"
                [ "$n" = 0 ] || printf ', %s commit(s) on no remote' "$n"
            fi
            echo
        done
    )"
    echo "source_url: $(clone_url "$origin")"
    echo "branch: $branch"
    echo "head: $(git rev-parse HEAD)"
    if [ "$(git rev-parse --is-shallow-repository)" = true ]; then echo "shallow: yes"; else echo "shallow: no"; fi
    echo "prompt: /handoff:pickup $note"
    if [ -z "$report" ]; then
        echo "left behind: 0"
    else
        echo "left behind: $(printf '%s\n' "$report" | wc -l | tr -d ' ')"
        printf '%s\n' "$report" | capped "  "
    fi
}

cmd_drop() {
    [ $# -eq 1 ] || usage
    local note branch pushed=""
    note="$(note_rel "$1")"
    if ! git ls-files --error-unmatch -- "$note" >/dev/null 2>&1; then
        [ -f "$note" ] || die "no such note: $note"
        rm -f -- "$note"
        echo "deleted $note"
        return 0
    fi
    branch="$(git symbolic-ref --quiet --short HEAD)" || branch=""
    case "$branch" in
        ""|main|master)
            git rm -q -- "$note"
            echo "deleted $note and staged the deletion; ${branch:-a detached HEAD} takes no handoff commits, so commit it as the first commit of the next work branch"
            return 0 ;;
    esac
    # Push only when the note reached the upstream: that copy is the one a later `remote` finds.
    if git cat-file -e "@{upstream}:$note" 2>/dev/null; then pushed=yes; fi
    git rm -q -- "$note"
    git commit -q -m "handoff: drop $(basename "$note" .md)" -- "$note" || die "could not commit the deletion of $note"
    echo "deleted $note and committed the deletion on $branch"
    if [ -n "$pushed" ]; then
        git push -q || die "push failed; the deletion is committed but only on this machine"
        echo "pushed $branch"
    fi
}

cmd_allowed() {
    [ $# -eq 1 ] || usage
    local command="$1" def settings
    # Only plain words: anything a shell would interpret could smuggle a second command past
    # a prefix rule.
    if ! printf '%s' "$command" | grep -qE '^[A-Za-z0-9 _./:=@%+,-]+$'; then
        echo ask; return 0
    fi
    def="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" && def="${def#origin/}" \
        || def="$(git ls-remote --symref origin HEAD 2>/dev/null | awk '/^ref:/ { sub("refs/heads/", "", $2); print $2; exit }')"
    [ -n "$def" ] || def=main
    git fetch -q origin "+refs/heads/$def:refs/remotes/origin/$def" 2>/dev/null || { echo ask; return 0; }
    settings="$(git show "refs/remotes/origin/$def:.claude/settings.json" 2>/dev/null)" || { echo ask; return 0; }
    printf '%s' "$settings" | python3 -I -c '
import json, sys
cmd = sys.argv[1]
try:
    perms = json.load(sys.stdin).get("permissions", {})
except Exception:
    print("ask"); sys.exit(0)
def matches(rule, allowing):
    if not (isinstance(rule, str) and rule.startswith("Bash(") and rule.endswith(")")):
        return False
    pat = rule[5:-1]
    for tail in (":*", " *"):
        if pat.endswith(tail):
            pre = pat[: -len(tail)]
            if "*" in pre or not (cmd == pre or cmd.startswith(pre + " ")):
                return False
            # An option in the part a wildcard matched (git fetch --upload-pack=..., git -c ...)
            # can make the command run something the rule never meant, so it does not count as
            # allowed. A deny rule still matches it.
            return not (allowing and any(w.startswith("-") for w in cmd[len(pre):].split()))
    return "*" not in pat and cmd == pat
deny = any(matches(r, False) for r in perms.get("deny", []) or [])
allow = any(matches(r, True) for r in perms.get("allow", []) or [])
print("allowed" if allow and not deny else "ask")
' "$command"
}

case "$cmd" in
    state) [ $# -eq 0 ] || usage; cmd_state ;;
    new) cmd_new "$@" ;;
    open) cmd_open "$@" ;;
    find) cmd_find "$@" ;;
    remote) cmd_remote "$@" ;;
    commit) cmd_commit "$@" ;;
    relay) cmd_relay "$@" ;;
    drop) cmd_drop "$@" ;;
    allowed) cmd_allowed "$@" ;;
    -h|--help|help) usage ;;
    *) usage ;;
esac
