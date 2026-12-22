#!/usr/bin/env bash
# sdd smoke test, area real-cli: optional: pins and archives against the real OpenSpec CLI (SDD_TEST_OPENSPEC).
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh real-cli
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- optional: the same pin and archive checks against the real OpenSpec CLI -----------------
# SDD_TEST_OPENSPEC=<dir whose node_modules holds @fission-ai/openspec> runs them. Without
# it they are skipped, so the tests stay offline, except in CI, which installs OpenSpec for this.
if [ -n "${SDD_TEST_OPENSPEC:-}" ]; then
    rr="$(fresh_repo)"
    bash "$INIT" --repo "$rr" --no-install >/dev/null
    ln -s "$SDD_TEST_OPENSPEC/node_modules" "$rr/node_modules"
    mkdir -p "$rr/openspec/specs/nav"
    printf '# nav Specification\n\n## Purpose\nHow a visitor moves between the pages and sections of the site.\n\n## Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show a menu.\n\n#### Scenario: Menu\n- **WHEN** a page loads\n- **THEN** the menu shows\n' > "$rr/openspec/specs/nav/spec.md"
    for c in a-real b-real; do
        mkdir -p "$rr/openspec/changes/$c/specs/nav"
        printf '# %s\n\n## Why\nThe menu needs to move so that visitors can find it on small screens.\n\n## What Changes\n- The menu moves.\n' "$c" > "$rr/openspec/changes/$c/proposal.md"
        printf -- '- [x] 1.1 Move the menu\n' > "$rr/openspec/changes/$c/tasks.md"
        printf '## MODIFIED Requirements\n\n### Requirement: NAV-1 Menu\nThe site SHALL show a menu (%s).\n\n#### Scenario: Menu\n- **WHEN** a page loads\n- **THEN** the menu shows\n' "$c" > "$rr/openspec/changes/$c/specs/nav/spec.md"
        (cd "$rr" && node scripts/sdd/sdd-specs.mjs pin "$c") >/dev/null || fail "real: pin $c"
    done
    git -C "$rr" add -A && git -C "$rr" commit -q -m changes
    out="$(bash "$rr/scripts/sdd/check-specs.sh" -C "$rr")" || { echo "$out"; fail "real: check-specs"; }
    rbase="$(git -C "$rr" rev-parse HEAD)"
    git -C "$rr" checkout -q -b archive
    bash "$rr/scripts/sdd/sdd-archive.sh" run -C "$rr" >/dev/null 2>&1 || fail "real: archive run"
    git -C "$rr" add -A && git -C "$rr" commit -q -m archive
    expect_exit 1 bash "$rr/scripts/sdd/sdd-archive.sh" verify -C "$rr" --base "$rbase" --result HEAD
    grep -q '^- b-real: nav / NAV-1 Menu changed since the delta was written' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "real: stale pin"; }
    out="$(node "$rr/scripts/sdd/sdd-specs.mjs" requirements -C "$rr" --base "$rbase" --result HEAD)" || { echo "$out"; fail "real: requirements"; }
    # With one change, no archive makes another's pins stale, so the same steps verify.
    git -C "$rr" checkout -q -b single "$rbase"
    git -C "$rr" rm -rq openspec/changes/b-real && git -C "$rr" commit -q -m single
    single="$(git -C "$rr" rev-parse HEAD)"
    bash "$rr/scripts/sdd/sdd-archive.sh" run -C "$rr" >/dev/null 2>&1 || fail "real: archive run, one change"
    git -C "$rr" add -A && git -C "$rr" commit -q -m archive
    expect_exit 0 bash "$rr/scripts/sdd/sdd-archive.sh" verify -C "$rr" --base "$single" --result HEAD
    [ "$(tail -n 1 "$TMP_ROOT/out")" = 'archive-mechanical: success' ] || { cat "$TMP_ROOT/out"; fail "real: a faithful archive"; }
    # Every open form the real parser counts can be ticked, so none is left stuck.
    git -C "$rr" checkout -q -b odd "$rbase"
    printf -- '- [ ] 1.1 a\n- [] 1.2 b\n- [~] 1.3 c\n-[ ] 1.4 d\n- [  ] 1.5 e\r\n' > "$rr/openspec/changes/a-real/tasks.md"
    git -C "$rr" commit -q -am odd-open
    obase="$(git -C "$rr" rev-parse HEAD)"
    printf -- '- [x] 1.1 a\n- [x] 1.2 b\n- [x] 1.3 c\n-[x] 1.4 d\n- [x] 1.5 e\r\n' > "$rr/openspec/changes/a-real/tasks.md"
    git -C "$rr" commit -q -am odd-ticked
    out="$(node "$rr/scripts/sdd/sdd-specs.mjs" requirements -C "$rr" --base "$obase" --result HEAD)" || { echo "$out"; fail "real: ticking every open form"; }
    printf -- '- [x] 1.1 a\n- [x] 1.2 b\n- [x] 1.3 c\n-[x] 1.4 d!\n- [x] 1.5 e\r\n' > "$rr/openspec/changes/a-real/tasks.md"
    git -C "$rr" commit -q -am odd-text
    expect_exit 1 node "$rr/scripts/sdd/sdd-specs.mjs" requirements -C "$rr" --base "$obase" --result HEAD
    grep -qx -- '- a-real: an active change on the base was edited' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "real: a tick with text not refused"; }
    # Skills come back however many are missing, and the user's own settings are never written.
    rcfg="$TMP_ROOT/real-config" && mkdir -p "$rcfg"
    gen_real() { CI= TF_BUILD= XDG_CONFIG_HOME="$rcfg" APPDATA="$rcfg" node "$rr/scripts/sdd/setup-agent-skills.mjs" >"$TMP_ROOT/gen.log" 2>&1 || { cat "$TMP_ROOT/gen.log"; fail "real: generating the skills"; }; }
    generated() { (cd "$rr/.claude" && find skills commands -type f | LC_ALL=C sort); }
    before="$(git -C "$rr" status --porcelain -uall)"
    gen_real
    all="$(generated)"
    # What it writes beside the ignored skills is what setup.sh's header and the README name.
    others="$(git -C "$rr" status --porcelain -uall | grep -vE '^\?\? openspec/(config\.yaml|specs/\.gitkeep|changes/archive/\.gitkeep)$' || true)"
    [ "$others" = "$before" ] || { echo "$others"; fail "real: OpenSpec wrote files no text names"; }
    printf '%s\n' "$all" | grep -q 'openspec-propose/SKILL.md' || { printf '%s\n' "$all"; fail "real: no propose skill"; }
    for gone in .claude/skills .claude/commands/opsx .claude/skills/openspec-propose; do
        rm -r "$rr/${gone:?}"
        [ "$gone" != .claude/skills/openspec-propose ] || rm "$rr/.claude/commands/opsx/propose.md"
        gen_real
        [ "$(generated)" = "$all" ] || { generated || true; fail "real: $gone did not come back"; }
    done
    [ -z "$(find "$rcfg" -type f)" ] || { find "$rcfg" -type f; fail "real: the user's OpenSpec settings were written"; }
    # A profile the user already has is kept, with a warning whose commands bring the rest back.
    mkdir -p "$rcfg/openspec"
    echo '{"profile":"custom","delivery":"commands","workflows":["apply"]}' > "$rcfg/openspec/config.json"
    gen_real
    grep '^setup-agent-skills: warning: your OpenSpec settings leave out skills and the workflows ' "$TMP_ROOT/gen.log" > "$TMP_ROOT/narrow" || { cat "$TMP_ROOT/gen.log"; fail "real: a narrowed profile not reported"; }
    grep -q 'propose' "$TMP_ROOT/narrow" || { cat "$TMP_ROOT/narrow"; fail "real: the missing workflows not named"; }
    grep -o '`bash scripts/sdd/openspec\.sh [^`]*`' "$TMP_ROOT/narrow" | tr -d '`' > "$TMP_ROOT/remedy"
    [ "$(grep -c . "$TMP_ROOT/remedy")" = 2 ] || { cat "$TMP_ROOT/narrow"; fail "real: the warning's commands"; }
    while read -r _ script args; do
        # shellcheck disable=SC2086 # the words of one command
        (cd "$rr" && XDG_CONFIG_HOME="$rcfg" APPDATA="$rcfg" bash "$script" $args < /dev/null) >/dev/null || fail "real: $script $args"
    done < "$TMP_ROOT/remedy"
    gen_real
    grep 'warning: your OpenSpec settings' "$TMP_ROOT/gen.log" && fail "real: still reported after the remedy"
    [ "$(generated)" = "$all" ] || { generated || true; fail "real: the warning's commands don't bring everything back"; }
    pass "real OpenSpec CLI: a narrowed profile is kept and reported, and the commands given undo it"
    pass "real OpenSpec CLI: missing skills and commands come back, all or some, with the user's settings untouched"
    pass "real OpenSpec CLI: pins, check-specs, a stale pin at archive time, a faithful archive, and ticking every open form"
elif [ -n "${GITHUB_ACTIONS:-}" ]; then
    # CI installs it for this area (test-sdd-scripts.yml): a skip there would be green and test nothing.
    fail "SDD_TEST_OPENSPEC isn't set in CI, so nothing was tested against the real OpenSpec CLI"
else
    echo "skip: real OpenSpec CLI: set SDD_TEST_OPENSPEC to a directory whose node_modules holds @fission-ai/openspec"
fi
