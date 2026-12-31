#!/usr/bin/env bash
set -euo pipefail

# create-pr.sh — Push the current branch and create a pull request on GitHub
# or Azure DevOps. Called by the craft-pr plugin command after crafting the
# title and description.
#
# Usage:
#   bash create-pr.sh --title "PR title" --body-file /tmp/body.md [--base <branch>] [--draft] [--skip-dirty-check] [--accept-open-tasks] [--images-checked] [--attach <label> <file>]...
#
# --attach names a local image for the text `_Attach: <label>_` in the body.
# On GitHub, when the installed gh can upload (2.103.0 or later), that text
# becomes the image. For each image that did not get into the PR, the script
# prints one line once the PR exists:
#   ATTACH_BY_HAND=<label>|<file>
# Its place in the description then still has that text, or, when an upload
# failed halfway, a broken image.
#
# Where gh's GraphQL calls are refused but its REST calls work (a Claude Code
# cloud session), the GitHub PR is found and opened with `gh api` instead of
# `gh pr`. gh uploads images only through `gh pr create`, so there every
# image is an ATTACH_BY_HAND line.
#
# Exit codes:
#   0 — PR created successfully
#   1 — Error (pre-flight failure, push failure, PR creation failure)
#   2 — Uncommitted changes detected (re-run with --skip-dirty-check to proceed)
#   3 — Spec-driven workflow rule broken (SDD_BLOCK from sdd-pr.sh); no override
#   4 — The OpenSpec change has unticked tasks that give no reason
#       (` - not done: <reason>` after the task text); re-run with
#       --accept-open-tasks to proceed. Checked before exit 2, so a re-run
#       after exit 4 can still stop at exit 2.
#   5 — The push would publish images nobody has confirmed as safe, one
#       BRANCH_IMAGE=<path>|<copy to look at> line each (see
#       branch-images.sh), or they could not be listed. Re-run with
#       --images-checked once every one has been looked at.
#
# On a spec-driven branch (see sdd-pr.sh) the PR's committed content is
# checked against the workflow's rules before anything is pushed. If the
# check itself cannot run (base not fetchable, script missing or failing
# before it found a broken rule), a warning is printed and the PR is created
# as before: a detection failure never blocks. Exits 2 to 5 keep the body
# file, and so does exit 1 for a bad argument.

# ── Arguments ────────────────────────────────────────────────────────

TITLE=""
BODY_FILE=""
BASE="main"
DRAFT=false
SKIP_DIRTY_CHECK=false
ACCEPT_OPEN_TASKS=false
IMAGES_CHECKED=false
ATTACH_LABELS=()
ATTACH_FILES=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --title)            TITLE="$2"; shift 2 ;;
        --body-file)        BODY_FILE="$2"; shift 2 ;;
        --base)             BASE="$2"; shift 2 ;;
        --draft)            DRAFT=true; shift ;;
        --skip-dirty-check) SKIP_DIRTY_CHECK=true; shift ;;
        --accept-open-tasks) ACCEPT_OPEN_TASKS=true; shift ;;
        --images-checked)   IMAGES_CHECKED=true; shift ;;
        --attach)
            [[ $# -ge 3 ]] || { echo "Error: --attach needs a label and a file." >&2; exit 1; }
            ATTACH_LABELS+=("$2"); ATTACH_FILES+=("$3"); shift 3 ;;
        *)                  echo "Error: Unknown argument: $1" >&2; exit 1 ;;
    esac
done

if [[ -z "$TITLE" ]]; then
    echo "Error: --title is required." >&2
    exit 1
fi

if [[ -z "$BODY_FILE" ]]; then
    echo "Error: --body-file is required." >&2
    exit 1
fi

if [[ ! -f "$BODY_FILE" ]]; then
    echo "Error: Body file not found: $BODY_FILE" >&2
    exit 1
fi

# Checked before anything is pushed, and before the cleanup trap is set, so the
# caller can correct the arguments and run again with the same body file.
bad_attach() {
    echo "Error: $1" >&2
    echo "Body file preserved at: $BODY_FILE" >&2
    exit 1
}
for ((i = 0; i < ${#ATTACH_LABELS[@]}; i++)); do
    case "${ATTACH_LABELS[$i]}" in
        ""|*[!A-Za-z0-9\ -]*)
            bad_attach "--attach label '${ATTACH_LABELS[$i]}' may have only letters, digits, spaces and hyphens." ;;
    esac
    if [[ ! -f "${ATTACH_FILES[$i]}" || ! -r "${ATTACH_FILES[$i]}" ]]; then
        bad_attach "--attach file not found or not readable: ${ATTACH_FILES[$i]}"
    fi
    for ((j = 0; j < i; j++)); do
        if [[ "${ATTACH_LABELS[$j]}" == "${ATTACH_LABELS[$i]}" ]]; then
            bad_attach "two --attach images are labeled '${ATTACH_LABELS[$i]}'."
        fi
    done
done

# ── Cleanup ──────────────────────────────────────────────────────────
# Always clean up temp files on exit, EXCEPT when exiting with code 2 to
# 5 — the caller may fix the branch or re-invoke with a flag, and needs
# the body file preserved.

KEEP_BODY=false
LS_REMOTE_ERR=""
UPLOAD_DIR=""
cleanup() {
    if [[ "$KEEP_BODY" == false ]]; then
        rm -f "$BODY_FILE"
    fi
    [[ -z "$UPLOAD_DIR" ]] || rm -rf "$UPLOAD_DIR"
    [[ -n "$LS_REMOTE_ERR" ]] && rm -f "$LS_REMOTE_ERR"
}
trap cleanup EXIT

# ── Detect platform ──────────────────────────────────────────────────

REMOTE_URL=$(git remote get-url origin 2>/dev/null) || {
    echo "Error: No 'origin' remote found." >&2
    exit 1
}

PLATFORM=""
if [[ "$REMOTE_URL" == *"github.com"* ]]; then
    PLATFORM="github"
elif [[ "$REMOTE_URL" == *"dev.azure.com"* ]] || [[ "$REMOTE_URL" == *"visualstudio.com"* ]]; then
    PLATFORM="azdo"
else
    echo "Error: Could not determine hosting platform from remote URL: $REMOTE_URL" >&2
    echo "PR creation is supported for GitHub and Azure DevOps." >&2
    exit 1
fi

BRANCH=$(git branch --show-current)
if [[ -z "$BRANCH" ]]; then
    echo "Error: Detached HEAD state. Check out a branch before creating a PR." >&2
    exit 1
fi

# ── Branch safety ────────────────────────────────────────────────────

if [[ "$BRANCH" == "main" || "$BRANCH" == "master" ]]; then
    echo "Error: Refusing to push to '$BRANCH'. Create a feature branch first." >&2
    exit 1
fi

if [[ "$BRANCH" == "$BASE" ]]; then
    echo "Error: Current branch ('$BRANCH') is the same as the base branch. Check out a different branch before creating a PR." >&2
    exit 1
fi

# ── Base branch exists on remote ────────────────────────────────────
# git ls-remote --exit-code returns 2 when the ref is not found, and
# other non-zero codes (typically 128) for network/auth failures. Split
# these so offline users don't see a misleading "branch not found."

LS_REMOTE_ERR=$(mktemp)
set +e
git ls-remote --exit-code --heads origin "$BASE" >/dev/null 2>"$LS_REMOTE_ERR"
LS_REMOTE_RC=$?
set -e
case "$LS_REMOTE_RC" in
    0)
        ;;
    2)
        echo "Error: Base branch '$BASE' does not exist on 'origin'." >&2
        echo "Verify the branch name or push it to the remote first." >&2
        exit 1
        ;;
    *)
        echo "Error: Could not verify base branch '$BASE' on 'origin' (git ls-remote exit $LS_REMOTE_RC):" >&2
        cat "$LS_REMOTE_ERR" >&2
        exit 1
        ;;
esac
# LS_REMOTE_ERR is cleaned by the EXIT trap

# ── Spec-driven workflow rules ──────────────────────────────────────
# Runs before the CLI pre-flight so it needs no gh/az and no network beyond
# the base fetch. Nothing has been pushed yet, so a block costs nothing.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SDD_SCRIPT="$SCRIPT_DIR/sdd-pr.sh"
SDD_OUT=""
SDD_RC=0
SDD_FETCH_ERR=""
if [[ ! -f "$SDD_SCRIPT" ]]; then
    echo "Warning: sdd-pr.sh not found next to create-pr.sh; spec-driven checks skipped." >&2
elif ! SDD_FETCH_ERR=$(git fetch -q origin "+refs/heads/$BASE:refs/remotes/origin/$BASE" 2>&1); then
    echo "Warning: could not fetch '$BASE' from origin; spec-driven checks skipped:" >&2
    # Indented, with any user:password@ in a URL masked.
    printf '%s\n' "$SDD_FETCH_ERR" | sed -e 's#://[^/@[:space:]]*@#://***@#g' -e 's/^/  /' >&2
else
    # sdd-pr.sh judges HEAD's commits only, which is what gets pushed.
    # Its SDD_BLOCK is honoured even when it later fails: a rule already
    # found broken is not "could not check".
    set +e
    SDD_OUT=$(bash "$SDD_SCRIPT" --base "refs/remotes/origin/$BASE")
    SDD_RC=$?
    set -e
    SDD_BLOCK=$(printf '%s\n' "$SDD_OUT" | sed -n 's/^SDD_BLOCK=//p')
    if [[ -n "$SDD_BLOCK" ]]; then
        KEEP_BODY=true
        echo "Error: this branch breaks the spec-driven workflow's rules ($SDD_BLOCK); no PR was created." >&2
        printf '%s\n' "$SDD_OUT" | sed -n 's/^SDD_BLOCK_MSG=/  - /p' >&2
        echo "Body file preserved at: $BODY_FILE" >&2
        exit 3
    fi
    if [[ "$SDD_RC" -ne 0 ]]; then
        echo "Warning: spec-driven checks could not run (sdd-pr.sh exit $SDD_RC); skipped." >&2
    else
        SDD_OPEN=$(printf '%s\n' "$SDD_OUT" | sed -n 's/^SDD_OPEN_TASK=//p')
        if [[ -n "$SDD_OPEN" && "$ACCEPT_OPEN_TASKS" == false ]]; then
            KEEP_BODY=true
            echo "Warning: the OpenSpec change has unticked tasks that give no reason:" >&2
            printf '%s\n' "$SDD_OPEN" | sed 's/^\([^|]*\)|/  - \1: /' >&2
            echo "Tick each one, or say why on its line (\`- [ ] 4.1 ... - not done: <reason>\`)," >&2
            echo "then commit; or re-run with --accept-open-tasks to open the PR anyway." >&2
            echo "Body file preserved at: $BODY_FILE" >&2
            exit 4
        fi
    fi
fi

# ── Pre-flight checks ───────────────────────────────────────────────

if [[ "$PLATFORM" == "github" ]]; then
    command -v gh >/dev/null 2>&1 || {
        echo "Error: GitHub CLI (gh) is required to create PRs on GitHub. Install from https://cli.github.com" >&2
        exit 1
    }
    # owner/repo is the last two parts of origin's path, whatever its form
    # (https://github.com/o/r.git, git@github.com:o/r.git, ssh://...).
    SLUG=$(printf '%s' "$REMOTE_URL" | sed -E -e 's#/+$##' -e 's#\.git$##' -e 's#^.*[/:]([^/:]+/[^/:]+)$#\1#')
    [[ "$SLUG" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || SLUG=""
    OWNER="${SLUG%%/*}"

    # `gh pr` needs GraphQL. `gh auth status` alone is no test: in a cloud
    # session it calls a token invalid that REST accepts.
    GH_MODE=""
    if gh api graphql -f query='{viewer{login}}' >/dev/null 2>&1; then
        GH_MODE=porcelain
    elif [[ -n "$SLUG" ]] && gh api "repos/$SLUG" --jq .full_name >/dev/null 2>&1; then
        GH_MODE=rest
        echo "GitHub's GraphQL API is refused here; using its REST API for $SLUG." >&2
    else
        echo "Error: Not authenticated with GitHub CLI. Run 'gh auth login'." >&2
        exit 1
    fi

    if [[ "$GH_MODE" == porcelain ]]; then
        EXISTING_PR=$(gh pr list --head "$BRANCH" --base "$BASE" --state open --json url --jq '.[0].url' 2>/dev/null || true)
    else
        EXISTING_PR=$(gh api -X GET "repos/$SLUG/pulls" -f head="$OWNER:$BRANCH" -f base="$BASE" -f state=open --jq '.[0].html_url // empty' 2>/dev/null || true)
    fi
    if [[ -n "$EXISTING_PR" ]]; then
        echo "Error: A PR already exists for this branch: $EXISTING_PR" >&2
        if [[ "$GH_MODE" == porcelain ]]; then
            echo "Use 'gh pr edit' to update it." >&2
        else
            echo "Update it with 'gh api -X PATCH repos/$SLUG/pulls/<number>'." >&2
        fi
        exit 1
    fi

elif [[ "$PLATFORM" == "azdo" ]]; then
    command -v az >/dev/null 2>&1 || {
        echo "Error: Azure CLI (az) is required to create PRs on Azure DevOps. Install from https://learn.microsoft.com/en-us/cli/azure/install-azure-cli" >&2
        exit 1
    }
    az extension show --name azure-devops -o none 2>/dev/null || {
        echo "Error: azure-devops extension missing. Run 'az extension add --name azure-devops'." >&2
        exit 1
    }
    az account show >/dev/null 2>&1 || {
        echo "Error: Not logged in to Azure CLI. Run 'az login'." >&2
        exit 1
    }

    EXISTING_PR=$(az repos pr list --detect --source-branch "$BRANCH" --target-branch "$BASE" --status active --query '[0].pullRequestId' -o tsv 2>/dev/null || true)
    if [[ -n "$EXISTING_PR" ]]; then
        echo "Error: A PR already exists for this branch (ID: $EXISTING_PR)." >&2
        echo "Use 'az repos pr update --id $EXISTING_PR' to update it." >&2
        exit 1
    fi
fi

# ── Dirty worktree check ────────────────────────────────────────────

if [[ "$SKIP_DIRTY_CHECK" == false ]] && [[ -n "$(git status --porcelain)" ]]; then
    KEEP_BODY=true
    echo "Warning: Uncommitted changes detected. These will not be included in the PR." >&2
    echo "Body file preserved at: $BODY_FILE" >&2
    exit 2
fi

# ── Images the push would publish ───────────────────────────────────
# Unlike the spec-driven check, this one blocks when it cannot run: a pushed
# secret cannot be taken back.

if [[ "$IMAGES_CHECKED" == false ]]; then
    IMAGES_RC=0
    BRANCH_IMAGES=$(bash "$SCRIPT_DIR/branch-images.sh" --base "refs/remotes/origin/$BASE") || IMAGES_RC=$?
    if [[ "$IMAGES_RC" -ne 0 || -n "$BRANCH_IMAGES" ]]; then
        KEEP_BODY=true
        [[ -z "$BRANCH_IMAGES" ]] || printf '%s\n' "$BRANCH_IMAGES"
        if [[ "$IMAGES_RC" -ne 0 ]]; then
            echo "Warning: the images in this branch's commits could not be listed (branch-images.sh exit $IMAGES_RC)." >&2
        fi
        echo "Pushing publishes every image in the branch's commits. Check them, then re-run with --images-checked." >&2
        echo "Body file preserved at: $BODY_FILE" >&2
        exit 5
    fi
fi

# ── Push ─────────────────────────────────────────────────────────────

echo "Pushing $BRANCH to origin..."
git push -u origin HEAD || {
    echo "Error: Push failed." >&2
    exit 1
}

# ── Images ───────────────────────────────────────────────────────────

# COPIES[i] is the name of the copy uploaded for image i, or empty while the
# user has to attach it.
COPIES=()
for ((i = 0; i < ${#ATTACH_LABELS[@]}; i++)); do
    COPIES+=("")
done
print_by_hand() {
    local i
    for ((i = 0; i < ${#ATTACH_LABELS[@]}; i++)); do
        [[ -n "${COPIES[$i]}" ]] || echo "ATTACH_BY_HAND=${ATTACH_LABELS[$i]}|${ATTACH_FILES[$i]}"
    done
}

# Writes UPLOAD_DIR/body.md, where each image gh can take is a reference to a
# copy beside it, and fills UPLOAD_ARGS and COPIES. Copies, because gh refuses
# the same file twice, and so that no local path reaches the body.
UPLOAD_ARGS=()
forget_uploads() {
    local i
    UPLOAD_ARGS=()
    for ((i = 0; i < ${#COPIES[@]}; i++)); do COPIES[$i]=""; done
}
prepare_uploads() {
    local help body place file ext i
    # gh 2.99.0 to 2.102.1 also have --attach, but look for the body's images
    # in the current folder, find none, and still report success. The help text
    # has these words since 2.103.0, which looks beside the body file.
    help=$(gh pr create --help 2>/dev/null) || return 0
    [[ "$help" == *--attach* && "$help" == *"relative to its directory"* ]] || return 0
    UPLOAD_DIR=$(mktemp -d) || return 0
    body=$(cat "$BODY_FILE")
    for ((i = 0; i < ${#ATTACH_LABELS[@]}; i++)); do
        place="_Attach: ${ATTACH_LABELS[$i]}_"
        file="${ATTACH_FILES[$i]}"
        # One file gh refuses (its type, empty, over 10 MB, or the 51st) stops
        # the whole upload, and one the body doesn't mention lands at its end.
        ext=$(printf '%s' "${file##*.}" | tr 'A-Z' 'a-z')
        case "$ext" in
            png|jpg|jpeg|gif|webp|svg) ;;
            *) continue ;;
        esac
        [[ -s "$file" && "$(wc -c < "$file")" -le 10000000 && "$body" == *"$place"* ]] || continue
        [[ ${#UPLOAD_ARGS[@]} -lt 100 ]] || continue
        cp "$file" "$UPLOAD_DIR/image-$i.$ext" || continue
        COPIES[$i]="image-$i.$ext"
        body="${body//"$place"/![${ATTACH_LABELS[$i]}](./${COPIES[$i]})}"
        UPLOAD_ARGS+=(--attach "$UPLOAD_DIR/${COPIES[$i]}")
    done
    printf '%s\n' "$body" > "$UPLOAD_DIR/body.md" || forget_uploads
}

# After gh stopped partway: a reference to a copy that is still in the PR's
# description did not upload. When the description can't be read, none counts.
drop_failed_uploads() {
    local sent i
    sent=$(gh pr view "$1" --json body --jq .body) || sent=""
    for ((i = 0; i < ${#COPIES[@]}; i++)); do
        if [[ -z "$sent" || "$sent" == *"(./${COPIES[$i]})"* ]]; then
            COPIES[$i]=""
        fi
    done
}

# ── Create PR ────────────────────────────────────────────────────────

if [[ "$PLATFORM" == "github" && "$GH_MODE" == rest ]]; then
    REST_ARGS=(gh api "repos/$SLUG/pulls" -f title="$TITLE" -f head="$BRANCH" -f base="$BASE" -F body=@"$BODY_FILE")
    if [[ "$DRAFT" == true ]]; then
        REST_ARGS+=(-F draft=true)
    fi
    if [[ ${#ATTACH_LABELS[@]} -gt 0 ]]; then
        echo "Warning: images can't be uploaded over GitHub's REST API; attach them by hand." >&2
    fi
    PR_URL=$("${REST_ARGS[@]}" --jq .html_url) || {
        echo "Error: PR creation failed; gh's message is above." >&2
        exit 1
    }
    printf '%s\n' "$PR_URL"
    print_by_hand

elif [[ "$PLATFORM" == "github" ]]; then
    GH_ARGS=(gh pr create --base "$BASE" --title "$TITLE" --body-file "$BODY_FILE")
    if [[ "$DRAFT" == true ]]; then
        GH_ARGS+=(--draft)
    fi
    if [[ ${#ATTACH_LABELS[@]} -gt 0 ]]; then
        prepare_uploads
    fi
    if [[ ${#UPLOAD_ARGS[@]} -gt 0 ]]; then
        # The last --body-file wins. gh prints the PR's URL on stdout whenever
        # it created one, even when an upload failed on the way.
        GH_RC=0
        PR_URL=$("${GH_ARGS[@]}" --body-file "$UPLOAD_DIR/body.md" "${UPLOAD_ARGS[@]}") || GH_RC=$?
        if [[ -n "$PR_URL" ]]; then
            printf '%s\n' "$PR_URL"
            if [[ "$GH_RC" -ne 0 ]]; then
                echo "Warning: the PR was created, but not every image uploaded; gh's message above says why." >&2
                drop_failed_uploads "$PR_URL"
            fi
        else
            echo "Warning: gh could not create the PR with its images (its message is above); creating it without them." >&2
            forget_uploads
            "${GH_ARGS[@]}"
        fi
    else
        "${GH_ARGS[@]}"
    fi
    print_by_hand

elif [[ "$PLATFORM" == "azdo" ]]; then
    AZ_ARGS=(az repos pr create --detect --target-branch "$BASE" --title "$TITLE")
    if [[ "$DRAFT" == true ]]; then
        AZ_ARGS+=(--draft true)
    fi

    # Try @file syntax first; fall back to create-then-update if it fails
    # (e.g. description exceeds length limit).
    AZ_ERR=$(mktemp)
    if ! "${AZ_ARGS[@]}" --description @"$BODY_FILE" 2>"$AZ_ERR"; then
        echo "Retrying with description update strategy..." >&2
        PR_ID=$("${AZ_ARGS[@]}" --description "See PR body" --query pullRequestId -o tsv) || {
            echo "Error: PR creation failed. Original error:" >&2
            cat "$AZ_ERR" >&2
            rm -f "$AZ_ERR"
            exit 1
        }
        if ! az repos pr update --id "$PR_ID" --detect --description @"$BODY_FILE"; then
            echo "Warning: PR created (ID: $PR_ID) but description could not be set." >&2
            echo "Update manually: az repos pr update --id $PR_ID" >&2
            print_by_hand
            cat "$AZ_ERR" >&2
            rm -f "$AZ_ERR"
            exit 1
        fi
        rm -f "$AZ_ERR"
        echo "PR created: $(az repos pr show --id "$PR_ID" --detect --query url -o tsv 2>/dev/null || echo "ID $PR_ID")"
    else
        rm -f "$AZ_ERR"
    fi
    print_by_hand
fi
