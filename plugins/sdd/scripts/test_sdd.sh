#!/usr/bin/env bash
# Smoke test for the sdd plugin's scripts: the installer (sdd-init.sh) and the scripts it
# installs into a repo (template/scripts/sdd/), against real git repos and a stub OpenSpec CLI,
# offline. The tests live in areas/<area>.sh, one area per file, sharing areas/lib.sh; this
# runs them one after another, each in a fresh shell, and prints how long each took.
#
#   bash plugins/sdd/scripts/test_sdd.sh                 # every area
#   bash plugins/sdd/scripts/test_sdd.sh init optout     # only these areas
#   bash plugins/sdd/scripts/test_sdd.sh --list          # the area names, one per line
#   SDD_TEST_OPENSPEC=<dir> bash plugins/sdd/scripts/test_sdd.sh real-cli   # against a real CLI
#
# The pure .mjs rules are unit tests: node --test "plugins/sdd/scripts/unit/*.test.mjs".
# Every area runs even when one fails; the exit status is 1 if any failed, 2 for a bad name.

set -uo pipefail
AREAS_DIR="$(cd "$(dirname "$0")" && pwd)/areas"

# In this order: the cheap checks first, so a broken script shows up within seconds.
ALL="usage texts verdict npm-scripts init symlinks spec-pin installed archive verify setup trusted-setup trusted-attacks old-node session-report pins specs-rules check-specs
settings workflow azure-init upgrade azure-commands azure-pr-merge azure-pr-refusals
azure-pr-failures azure-pr-completion azure-pr-attacks azure-pr-checkout azure-pr-find
pipeline real-cli optout cloud-setup default-branch"

if [ "${1:-}" = --list ]; then
    printf '%s\n' $ALL
    exit 0
fi

areas=("$@")
[ $# -gt 0 ] || areas=($ALL)
for a in "${areas[@]}"; do
    case " $(printf '%s ' $ALL)" in
        *" $a "*) ;;
        *) echo "test_sdd.sh: no area named '$a'; --list prints them" >&2; exit 2 ;;
    esac
done

failed=()
start=$SECONDS
for a in "${areas[@]}"; do
    echo "== $a"
    t=$SECONDS
    # From the plugin's own directory, inside a git checkout, wherever it was started from.
    if (cd "$AREAS_DIR/.." && bash "$AREAS_DIR/$a.sh"); then
        echo "== $a: done in $((SECONDS - t))s"
    else
        echo "== $a: FAILED after $((SECONDS - t))s"
        failed+=("$a")
    fi
done

if [ ${#failed[@]} -gt 0 ]; then
    echo "test_sdd.sh: ${#failed[@]} of ${#areas[@]} areas failed in $((SECONDS - start))s: ${failed[*]}"
    exit 1
fi
echo "test_sdd.sh: ${#areas[@]} areas passed in $((SECONDS - start))s"
