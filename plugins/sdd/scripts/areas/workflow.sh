#!/usr/bin/env bash
# sdd smoke test, area workflow: sdd-checks.yml: the merge-commit fetch carries the token.
# Run it through the runner: bash plugins/sdd/scripts/test_sdd.sh workflow
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# --- sdd-checks.yml: the merge-commit fetch carries the token (private repositories) ------
WF="$SCRIPT_DIR/../template/.github/workflows/sdd-checks.yml"
[ "$(grep -c 'GITHUB_TOKEN: ${{ github.token }}' "$WF")" = 2 ] || fail "the token should reach exactly two steps"
awk '/- name: Fetch the PR.s merge commit as data/ { f = 1 } f && /^      - name:/ && !/Fetch/ { exit } f && r { sub(/^          /, ""); print } f && /run: \|/ { r = 1 }' "$WF" > "$TMP_ROOT/fetch.sh"
grep -q 'git fetch' "$TMP_ROOT/fetch.sh" || fail "could not extract the fetch step"
# An origin that, like a private repository, refuses a fetch without the token.
wo="$TMP_ROOT/wf-origin" && wc="$TMP_ROOT/wf-clone"
git init -q -b main "$wo" && git -C "$wo" -c user.email=t@e -c user.name=t commit -q --allow-empty -m base
git -C "$wo" checkout -q -b pr-head && git -C "$wo" -c user.email=t@e -c user.name=t commit -q --allow-empty -m head
git -C "$wo" checkout -q main && git -C "$wo" -c user.email=t@e -c user.name=t merge -q --no-ff --no-edit pr-head
git -C "$wo" update-ref refs/pull/5/merge HEAD
git clone -q "$wo" "$wc"
gfake="$TMP_ROOT/gitfake" && mkdir -p "$gfake"
real_git="$(command -v git)"
cat > "$gfake/git" <<EOF
#!/bin/bash
if [ "\$1" = fetch ]; then
    want="AUTHORIZATION: basic \$(printf 'x-access-token:%s' secret-token | base64 | tr -d '\n')"
    if [ "\${GIT_CONFIG_COUNT:-}" != 1 ] || [ "\${GIT_CONFIG_KEY_0:-}" != "http.https://github.com/.extraheader" ] || [ "\${GIT_CONFIG_VALUE_0:-}" != "\$want" ]; then
        echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" >&2
        exit 128
    fi
fi
exec "$real_git" "\$@"
EOF
printf '#!/bin/bash\nexit 0\n' > "$gfake/sleep"
chmod +x "$gfake/git" "$gfake/sleep"
head_sha="$(git -C "$wo" rev-parse pr-head)"
: > "$TMP_ROOT/gh-output"
(cd "$wc" && PATH="$gfake:$PATH" PR=5 HEAD_SHA="$head_sha" SERVER_URL=https://github.com GITHUB_TOKEN=secret-token \
    GITHUB_OUTPUT="$TMP_ROOT/gh-output" bash -e "$TMP_ROOT/fetch.sh") >"$TMP_ROOT/out" 2>&1 || { cat "$TMP_ROOT/out"; fail "fetch step failed with the token"; }
grep -qx "result=$(git -C "$wo" rev-parse refs/pull/5/merge)" "$TMP_ROOT/gh-output" || fail "fetch step output"
[ -z "$(git -C "$wc" config --get-regexp 'extraheader' || true)" ] || fail "the token was stored in .git/config"
fetch_wrong() {
    cd "$wc" && PATH="$gfake:$PATH" PR=5 HEAD_SHA="$head_sha" SERVER_URL=https://github.com GITHUB_TOKEN=wrong \
        GITHUB_OUTPUT="$TMP_ROOT/gh-output" bash -e "$TMP_ROOT/fetch.sh"
}
expect_exit 1 fetch_wrong
cd "$SCRIPT_DIR"
grep -q '^  | fatal: could not read Username' "$TMP_ROOT/out" || { cat "$TMP_ROOT/out"; fail "git's error not shown, quoted"; }
grep -qx 'archive-mechanical: failure' "$TMP_ROOT/out" || fail "no verdict when the fetch fails"
pass "the workflow fetches the merge commit with the token, and shows git's error when it can't"
