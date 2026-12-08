#!/usr/bin/env bash
# Smoke test for scripts/run-all-tests.sh, against small test lists of its own
# (RUN_ALL_TESTS_MANIFEST), plus two checks that the real lists keep up with the repository:
# every test file is in scripts/all-tests.txt, and every Windows PowerShell 5.1 test CI runs is in
# scripts/Invoke-TestsInWsl.ps1.
#
# Invoke: bash scripts/test_run-all-tests.sh

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SUT="$SCRIPT_DIR/run-all-tests.sh"

fail=0
pass=0

TEST_TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TEST_TMPDIR"' EXIT

check() {
    local label="$1"; shift
    if "$@"; then pass=$((pass + 1)); echo "  PASS $label"
    else fail=$((fail + 1)); echo "  FAIL $label"; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
not_contains() { ! contains "$1" "$2"; }

# Runs the runner against list $1 with the remaining arguments; sets OUT and CODE.
run_with() {
    local list="$1"; shift
    OUT="$(RUN_ALL_TESTS_MANIFEST="$list" bash "$SUT" "$@" 2>&1)"
    CODE=$?
}

manifest() { printf '%s\n' "$@" > "$TEST_TMPDIR/list"; printf '%s' "$TEST_TMPDIR/list"; }

echo "1) usage"
L="$(manifest 'a | - | true' 'b | - | true')"
run_with "$L" --list
check "--list exits 0" [ "$CODE" = 0 ]
check "--list prints the names in order" [ "$OUT" = "$(printf 'a\nb')" ]
run_with "$L" nope
check "an unknown name exits 2" [ "$CODE" = 2 ]
check "an unknown name says so" contains "$OUT" "no test named 'nope'"
run_with "$L" --bogus
check "an unknown option exits 2" [ "$CODE" = 2 ]
run_with "$L" --list a
check "--list with a name exits 2" [ "$CODE" = 2 ]
OUT="$(RUN_ALL_TESTS_MANIFEST="$TEST_TMPDIR/none" bash "$SUT" 2>&1)"; CODE=$?
check "a missing list exits 2" [ "$CODE" = 2 ]

echo "2) a malformed list is refused before anything runs"
run_with "$(manifest 'a | true')"
check "a line without two separators exits 2" [ "$CODE" = 2 ]
run_with "$(manifest 'a | - | touch '"$TEST_TMPDIR/ran" 'a | - | true')"
check "a name listed twice exits 2" [ "$CODE" = 2 ]
check "nothing ran" [ ! -e "$TEST_TMPDIR/ran" ]
run_with "$(manifest 'a | python4 | true')"
check "an unknown requirement exits 2" [ "$CODE" = 2 ]
check "an unknown requirement is named" contains "$OUT" "unknown requirement 'python4'"
run_with "$(manifest ' | - | true')"
check "a line without a name exits 2" [ "$CODE" = 2 ]

echo "3) pass, fail and skip"
mkdir -p "$TEST_TMPDIR/oldnode"
printf '#!/bin/sh\necho v18.20.8\n' > "$TEST_TMPDIR/oldnode/node"
chmod +x "$TEST_TMPDIR/oldnode/node"
L="$(manifest '# a comment' '' '   # an indented comment' 'good | - | echo fine' \
    'bad | - | echo first-line; echo the-reason-it-failed; exit 3' \
    'long | - | i=1; while [ $i -le 40 ]; do echo "line-$i"; i=$((i + 1)); done; exit 1' \
    'after | - | true' \
    'new-node | node22 | echo should-not-run')"
OUT="$(PATH="$TEST_TMPDIR/oldnode:$PATH" RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" 2>&1)"; CODE=$?
check "a failure exits 1" [ "$CODE" = 1 ]
check "the passing test is reported" contains "$OUT" "PASS  good"
check "the failing test is reported" contains "$OUT" "FAIL  bad"
check "the failing test's output is shown" contains "$OUT" "the-reason-it-failed"
check "a test after a failing one still runs" contains "$OUT" "PASS  after"
check "a long failure shows its last 25 lines" contains "$OUT" "line-16"
check "and not the earlier ones" not_contains "$OUT" "line-15"
check "a missing requirement skips, with the reason" contains "$OUT" "SKIP  new-node: needs node 22 or later, found node 18.20.8"
check "a skipped test does not run" not_contains "$OUT" "should-not-run"
check "the summary counts each" contains "$OUT" "2 passed, 2 failed, 1 skipped"
check "the summary names the skipped test" contains "$OUT" "  skipped: new-node (needs node 22"
check "the summary names the failed tests" contains "$OUT" "  failed:  bad"
logs="$(printf '%s\n' "$OUT" | sed -n 's/^  logs: *//p')"
check "the logs are kept after a failure" [ -f "$logs/bad.log" ]
rm -rf "$logs"

echo "4) what a test sees"
mkdir -p "$TEST_TMPDIR/home" "$TEST_TMPDIR/xdg/git" "$TEST_TMPDIR/logs"
printf '[user]\n\temail = me@example.com\n[core]\n\thooksPath = /no/such/hooks\n' > "$TEST_TMPDIR/home/.gitconfig"
echo '*.secret' > "$TEST_TMPDIR/xdg/git/ignore"
L="$(manifest \
    'pipes | - | false || echo ok | grep -q ok' \
    'root | - | test -f scripts/all-tests.txt' \
    'identity | - | d="$(mktemp -d)" && git init -q "$d" && test "$(git -C "$d" config --get user.email)" = ci@example.com; r=$?; rm -rf "$d"; exit $r' \
    'no-hooks | - | d="$(mktemp -d)" && git init -q "$d" && test -z "$(git -C "$d" config --get core.hooksPath)"; r=$?; rm -rf "$d"; exit $r' \
    'no-global-ignore | - | d="$(mktemp -d)" && git init -q "$d" && : > "$d/x.secret" && ! git -C "$d" check-ignore -q x.secret; r=$?; rm -rf "$d"; exit $r' \
    'no-git-dir | - | test -z "${GIT_DIR:-}${GIT_INDEX_FILE:-}"' \
    'no-stdin | - | ! read -r x')"
# The caller's own config, ignore file and git variables, as if the runner were started from a
# shell (or another runner) that has them: none may reach a test. The git checks run in a fresh
# repository, as this checkout's own .git/config may set an email or hooks of its own.
OUT="$(cd "$TEST_TMPDIR" && echo data | HOME="$TEST_TMPDIR/home" GIT_CONFIG_GLOBAL="$TEST_TMPDIR/home/.gitconfig" \
    XDG_CONFIG_HOME="$TEST_TMPDIR/xdg" GIT_DIR=/no/such/git GIT_INDEX_FILE=/no/such/index TMPDIR="$TEST_TMPDIR/logs" \
    RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" 2>&1)"; CODE=$?
check "all pass, exit 0" [ "$CODE" = 0 ]
check "a command keeps its | and ||" contains "$OUT" "PASS  pipes"
check "tests run from the repository root, wherever the runner starts" contains "$OUT" "PASS  root"
check "git sees the CI identity, not the user's" contains "$OUT" "PASS  identity"
check "git sees no core.hooksPath from the user's config" contains "$OUT" "PASS  no-hooks"
check "git reads no global ignore file of the user's" contains "$OUT" "PASS  no-global-ignore"
check "inherited GIT_DIR and GIT_INDEX_FILE are cleared" contains "$OUT" "PASS  no-git-dir"
check "a test's stdin is empty, whatever the runner's is" contains "$OUT" "PASS  no-stdin"
check "no logs are left when everything passed" [ -z "$(ls -A "$TEST_TMPDIR/logs")" ]

echo "5) selecting tests"
L="$(manifest 'a | - | echo ran-a' 'b | - | echo ran-b' 'c | - | echo ran-c')"
run_with "$L" c a
check "only the named tests run" not_contains "$OUT" "PASS  b"
check "they run in the order given" [ "$(printf '%s\n' "$OUT" | grep -E '^PASS' | cut -c7-7 | tr -d '\n')" = ca ]

echo "6) a CRLF list"
# A carriage return left on a command would make `true` the unknown command `true\r`.
printf 'a | - | true\r\nb | - | test x = x\r\n' > "$TEST_TMPDIR/crlf"
run_with "$TEST_TMPDIR/crlf"
check "a CRLF list runs, without carriage returns in commands" [ "$CODE" = 0 ]

echo "7) skips are not a pass"
L="$(manifest 'ok | - | true' 'new-node | node22 | true')"
OUT="$(PATH="$TEST_TMPDIR/oldnode:$PATH" RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" 2>&1)"; CODE=$?
check "a full run with a skip and a pass exits 0" [ "$CODE" = 0 ]
OUT="$(PATH="$TEST_TMPDIR/oldnode:$PATH" RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" ok new-node 2>&1)"; CODE=$?
check "a skipped test named on the command line exits 1" [ "$CODE" = 1 ]
check "and says so" contains "$OUT" "named on the command line was skipped"
L="$(manifest 'new-node | node22 | true')"
OUT="$(PATH="$TEST_TMPDIR/oldnode:$PATH" RUN_ALL_TESTS_MANIFEST="$L" bash "$SUT" 2>&1)"; CODE=$?
check "a run where everything was skipped exits 1" [ "$CODE" = 1 ]

echo "8) refusals before anything runs"
run_with "$(manifest '../escape | - | true')"
check "a name that is not a plain file name exits 2" [ "$CODE" = 2 ]
run_with "$(manifest 'a | * | true')"
check "a requirement is not glob-expanded" contains "$OUT" "unknown requirement '*'"
OUT="$(TMPDIR="$TEST_TMPDIR/no/such/dir" RUN_ALL_TESTS_MANIFEST="$(manifest 'a | - | true')" bash "$SUT" 2>&1)"; CODE=$?
check "an unusable TMPDIR exits 2" [ "$CODE" = 2 ]
mkdir -p "$TEST_TMPDIR/back\\slash #x"
OUT="$(TMPDIR="$TEST_TMPDIR/back\\slash #x" RUN_ALL_TESTS_MANIFEST="$(manifest 'a | - | true')" bash "$SUT" 2>&1)"; CODE=$?
check "a TMPDIR with a backslash and a # in it works" [ "$CODE" = 0 ]
mkdir -p "$TEST_TMPDIR/oldgit"
printf '#!/bin/sh\ncase "$1" in --version) echo "git version 2.25.1" ;; config) echo me@example.com ;; esac\n' > "$TEST_TMPDIR/oldgit/git"
chmod +x "$TEST_TMPDIR/oldgit/git"
OUT="$(PATH="$TEST_TMPDIR/oldgit:$PATH" RUN_ALL_TESTS_MANIFEST="$(manifest 'a | - | true')" bash "$SUT" 2>&1)"; CODE=$?
check "a git that ignores GIT_CONFIG_GLOBAL exits 2" [ "$CODE" = 2 ]
check "and names the version needed" contains "$OUT" "git 2.32 or later"

echo "9) the real lists keep up with the repository"
# The scripts a list's tests run, one per line: each word that directly follows an interpreter
# (bash, sh, python3, python, node) or -File, without quotes or a leading ./. So `bash -n x.sh`
# (a syntax check), `echo x.sh` and a `# x.sh` comment do not count as running x.sh.
listed_words() {
    tr -d '\r' < "$1" | grep -v '^[[:space:]]*#' | grep '|' | cut -d'|' -f3- | awk '
        { sub(/(^|[[:space:]])#.*$/, ""); gsub(/[;&|]/, " "); gsub(/["'\'']/, "")
          prev = ""
          for (i = 1; i <= NF; i++) {
              w = $i; sub(/^\.\//, "", w)
              if (prev ~ /^(bash|sh|python3|python|node|-File)$/) print w
              prev = $i
          } }'
}
# The test files a scan of the repository finds, tracked or new; sdd's areas and unit tests are
# run by test_sdd.sh and node --test, through their own entries.
repo_test_files() {
    (cd "$REPO_ROOT" && git ls-files -co --exclude-standard) \
        | grep -E '(^|/)(test[-_][^/]*|[^/]*[-_.]test)\.(sh|py|ps1|mjs|js)$' \
        | grep -vE '^plugins/sdd/scripts/(areas|unit)/'
}
# Prints the files among $2... that list $1 does not run.
unlisted() {
    local list="$1" words f; shift
    words="$(listed_words "$list")"
    for f in "$@"; do printf '%s\n' "$words" | grep -qxF "$f" || printf '%s\n' "$f"; done
}
# The script each `shell: powershell` step of a workflow runs (its run's first word, with / for
# \ and no leading ./), in whatever order the step's keys come, CRLF or not. Inline scripts
# (`run: |`) are skipped. A powershell shell this cannot pair with a run, such as one set under
# `defaults:`, prints UNREADABLE, so the comparison fails instead of missing the step.
powershell_steps() {
    tr -d '\r' < "$1" | awk '
        function flush() {
            if (shell == "powershell") {
                if (run == "") print "UNREADABLE-powershell-step"
                else if (run ~ /\.ps1$/) print run
            }
            shell = ""; run = ""
        }
        /^[[:space:]]*- / { flush() }
        { line = $0; sub(/^[[:space:]]*(- )?[[:space:]]*/, "", line); sub(/[[:space:]]+#.*$/, "", line)
          gsub(/["'\'']/, "", line) }
        line ~ /^shell:/ { shell = line; sub(/^shell:[[:space:]]*/, "", shell); sub(/[[:space:]].*$/, "", shell) }
        line ~ /^run:/ { run = line; sub(/^run:[[:space:]]*/, "", run); sub(/[[:space:]].*$/, "", run)
          gsub(/\\/, "/", run); sub(/^\.\//, "", run) }
        END { flush() }'
}

cat > "$TEST_TMPDIR/fake-list" <<'ENDOFLIST'
# scripts/test_a.sh is mentioned here
b | - | bash scripts/test_b.sh.old
c | - | bash scripts/test_c.sh; true
d | - | bash -n scripts/test_d.sh
e | - | echo scripts/test_e.sh
f | - | bash ./scripts/test_f.sh
g | - | python3 "scripts/test_g.py"
h | - | bash scripts/test_h.sh # bash scripts/test_i.sh
j | - | true&&pwsh -NoProfile -File 'scripts/test-j.ps1'
ENDOFLIST
check "the list reader counts only scripts an interpreter runs, not ones syntax-checked, echoed, commented or named in a longer word" \
    [ "$(unlisted "$TEST_TMPDIR/fake-list" scripts/test_a.sh scripts/test_b.sh scripts/test_c.sh scripts/test_d.sh scripts/test_e.sh \
        scripts/test_f.sh scripts/test_g.py scripts/test_h.sh scripts/test_i.sh scripts/test-j.ps1 | tr '\n' ' ')" \
        = "scripts/test_a.sh scripts/test_b.sh scripts/test_d.sh scripts/test_e.sh scripts/test_i.sh " ]
printf 'jobs:\r\n  j:\r\n    steps:\r\n      - name: a\r\n        run: ./scripts/first.ps1\r\n        shell: powershell  # 5.1\r\n      - name: b\r\n        shell: pwsh\r\n        run: ./scripts/second.ps1\r\n      - shell: powershell\r\n        run: ./scripts/third.ps1\r\n      - shell: powershell\r\n        run: |\r\n          Write-Host inline\r\n      - shell: "powershell"\r\n        run: .\\scripts\\fourth.ps1 -Verbose\r\n      - shell: powershell {0}\r\n        run: '"'"'scripts/fifth.ps1'"'"'\r\n' > "$TEST_TMPDIR/fake.yml"
check "the workflow reader takes CRLF, key order, comments, quotes, arguments, backslashes and {0}, and skips pwsh and inline scripts" \
    [ "$(powershell_steps "$TEST_TMPDIR/fake.yml" | tr '\n' ' ')" = "scripts/first.ps1 scripts/third.ps1 scripts/fourth.ps1 scripts/fifth.ps1 " ]
printf 'jobs:\n  j:\n    defaults:\n      run:\n        shell: powershell\n    steps:\n      - run: ./scripts/sixth.ps1\n' > "$TEST_TMPDIR/defaults.yml"
check "a powershell shell set under defaults: is flagged, not missed" \
    contains "$(powershell_steps "$TEST_TMPDIR/defaults.yml")" UNREADABLE

run_with "$SCRIPT_DIR/all-tests.txt" --list
check "scripts/all-tests.txt parses" [ "$CODE" = 0 ]
files="$(repo_test_files)"
check "the scan finds the repository's test files" [ "$(printf '%s\n' "$files" | grep -c .)" -ge 30 ]
# shellcheck disable=SC2086 # the paths hold no spaces; the scan's regex allows none
missing_files="$(unlisted "$SCRIPT_DIR/all-tests.txt" $files | tr '\n' ' ')"
[ -z "$missing_files" ] || echo "    not in scripts/all-tests.txt: $missing_files"
check "every test file in the repository is in scripts/all-tests.txt" [ -z "$missing_files" ]
missing_paths=""
for w in $(listed_words "$SCRIPT_DIR/all-tests.txt" | grep -E '^[A-Za-z0-9_./-]+\.(sh|py|ps1)$'); do
    [ -f "$REPO_ROOT/$w" ] || missing_paths="$missing_paths $w"
done
[ -z "$missing_paths" ] || echo "    in scripts/all-tests.txt but not on disk:$missing_paths"
check "every script scripts/all-tests.txt runs exists" [ -z "$missing_paths" ]

ci_win="$(for y in "$REPO_ROOT/.github/workflows/"*.yml "$REPO_ROOT/.github/workflows/"*.yaml; do
    [ -f "$y" ] && powershell_steps "$y"; done | sort -u)"
local_win="$(tr -d '\r' < "$SCRIPT_DIR/Invoke-TestsInWsl.ps1" \
    | sed -n '/^\$WindowsPowerShellTests = @(/,/^)/p' | grep -o "'[^']*'" | tr -d "'" | sort -u)"
check "the workflows run some tests under Windows PowerShell 5.1" [ -n "$ci_win" ]
[ "$ci_win" = "$local_win" ] || printf '    CI runs under 5.1:\n%s\n    Invoke-TestsInWsl.ps1 runs:\n%s\n' "$ci_win" "$local_win"
check "Invoke-TestsInWsl.ps1 runs exactly the tests CI runs under Windows PowerShell 5.1" [ "$ci_win" = "$local_win" ]

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
