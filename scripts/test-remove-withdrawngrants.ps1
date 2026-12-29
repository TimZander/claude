# Unit tests for Read-WithdrawnGrants and Remove-WithdrawnGrants
# (scripts/Remove-WithdrawnGrants.ps1). Runs under Windows PowerShell 5.1 and
# PowerShell 7:
#   powershell -File scripts/test-remove-withdrawngrants.ps1
# Exit 0 on pass, 1 on failure.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Remove-WithdrawnGrants.ps1')
$RepoRoot = Split-Path $PSScriptRoot -Parent

$script:fail = 0
function Assert($cond, $desc) {
    if ($cond) { Write-Host "  ok: $desc" }
    else { Write-Host "  FAIL: $desc"; $script:fail++ }
}
function Test-SameList($a, $b) {
    $a = @($a); $b = @($b)
    if ($a.Count -ne $b.Count) { return $false }
    for ($i = 0; $i -lt $a.Count; $i++) { if (-not ($a[$i] -ceq $b[$i])) { return $false } }
    return $true
}

$withdrawn = @('Bash(git log:*)', 'Bash(gh pr view:*)')

# --- Remove-WithdrawnGrants ---

# Withdrawn entries go, the personal one stays, removals come back in order.
$s = '{ "permissions": { "allow": ["Bash(dotnet test *)", "Bash(git log:*)", "Bash(gh pr view:*)"] }, "tui": "x" }' | ConvertFrom-Json
$removed = @(Remove-WithdrawnGrants -Settings $s -Withdrawn $withdrawn)
Assert (Test-SameList $removed @('Bash(git log:*)', 'Bash(gh pr view:*)')) "removed entries reported in file order"
Assert (Test-SameList $s.permissions.allow @('Bash(dotnet test *)')) "personal entry kept"
Assert ($s.tui -eq 'x') "unrelated keys survive"
Assert (($s | ConvertTo-Json -Depth 10) -match '"allow":\s*\[') "one remaining entry still serializes as an ARRAY"
Assert (@(Remove-WithdrawnGrants -Settings $s -Withdrawn $withdrawn).Count -eq 0) "second pass removes nothing (idempotent)"

# Removing every entry leaves an empty array, not null or a dropped key.
$s3 = '{ "permissions": { "allow": ["Bash(git log:*)"] } }' | ConvertFrom-Json
$r3 = @(Remove-WithdrawnGrants -Settings $s3 -Withdrawn $withdrawn)
Assert ($r3.Count -eq 1 -and $r3[0] -ceq 'Bash(git log:*)') "a single removal comes back as one string"
Assert (($s3 | ConvertTo-Json -Depth 10) -match '"allow":\s*\[\s*\]') "allow emptied to [] (not null or dropped)"

# The match is exact and case-sensitive; the same near misses as the Python test.
$near = @('bash(git log:*)', 'Bash(git log:* )', 'Bash(git log:*) ', 'Bash(GIT LOG:*)', 'Bash(git log *)')
$s4 = [PSCustomObject]@{ permissions = [PSCustomObject]@{ allow = [object[]]$near } }
$r4 = @(Remove-WithdrawnGrants -Settings $s4 -Withdrawn $withdrawn)
Assert ($r4.Count -eq 0 -and (Test-SameList $s4.permissions.allow $near)) "near-miss entries (case, spacing, the space form) are kept"

# Nothing to remove: the allow array is left as it was (same object, same order).
$s4b = '{ "permissions": { "allow": ["b", "a"] } }' | ConvertFrom-Json
$before = $s4b.permissions.allow
[void]@(Remove-WithdrawnGrants -Settings $s4b -Withdrawn $withdrawn)
Assert ([object]::ReferenceEquals($before, $s4b.permissions.allow)) "allow untouched when nothing is removed"

# ask and deny rules with the same text are never touched.
$s5 = '{ "permissions": { "allow": [], "ask": ["Bash(git log:*)"], "deny": ["Bash(gh pr view:*)"] } }' | ConvertFrom-Json
$r5 = @(Remove-WithdrawnGrants -Settings $s5 -Withdrawn $withdrawn)
Assert ($r5.Count -eq 0 -and @($s5.permissions.ask).Count -eq 1 -and @($s5.permissions.deny).Count -eq 1) "ask and deny rules untouched"

# -List ask removes from ask only.
$s5b = '{ "permissions": { "allow": ["Bash(git log:*)"], "ask": ["Bash(git log:*)", "Bash(mine *)"], "deny": ["Bash(git log:*)"] } }' | ConvertFrom-Json
$r5b = @(Remove-WithdrawnGrants -Settings $s5b -Withdrawn $withdrawn -List ask)
Assert ((Test-SameList $r5b @('Bash(git log:*)')) -and (Test-SameList $s5b.permissions.ask @('Bash(mine *)'))) "a withdrawn ask rule is removed from ask, a personal one kept"
Assert (@($s5b.permissions.allow).Count -eq 1 -and @($s5b.permissions.deny).Count -eq 1) "withdrawing an ask rule leaves allow and deny alone"

# Non-string allow items stay in place; every copy of a withdrawn entry goes.
$s6 = '{ "permissions": { "allow": [{"a": 1}, "Bash(git log:*)", 7, null, "x", "Bash(git log:*)"] } }' | ConvertFrom-Json
$r6 = @(Remove-WithdrawnGrants -Settings $s6 -Withdrawn $withdrawn)
$a6 = @($s6.permissions.allow)
Assert (Test-SameList $r6 @('Bash(git log:*)', 'Bash(git log:*)')) "every copy of a withdrawn entry is removed and reported"
Assert ($a6.Count -eq 4 -and $a6[0].a -eq 1 -and $a6[1] -eq 7 -and $null -eq $a6[2] -and $a6[3] -ceq 'x') "non-string allow items stay in place"

# Shapes with nothing to remove are left alone and never throw.
foreach ($json in @('{ "tui": "x" }', '{ "permissions": null }', '{ "permissions": "x" }', '{ "permissions": ["x"] }',
                    '{ "permissions": { "allow": null } }', '{ "permissions": { "allow": "Bash(git log:*)" } }',
                    '{ "permissions": { "Allow": ["Bash(git log:*)"] } }', '{ "Permissions": { "allow": ["Bash(git log:*)"] } }',
                    '{ "permissions": { "deny": ["x"] } }')) {
    $o = $json | ConvertFrom-Json
    $snapshot = $o | ConvertTo-Json -Depth 10
    $r = @(Remove-WithdrawnGrants -Settings $o -Withdrawn $withdrawn)
    Assert ($r.Count -eq 0 -and ($o | ConvertTo-Json -Depth 10) -ceq $snapshot) "left alone: $json"
}
Assert (@(Remove-WithdrawnGrants -Settings $null -Withdrawn $withdrawn).Count -eq 0) "null settings: nothing removed"
$s7 = '{ "permissions": { "allow": ["Bash(git log:*)"] } }' | ConvertFrom-Json
Assert (@(Remove-WithdrawnGrants -Settings $s7 -Withdrawn $null).Count -eq 0 -and @($s7.permissions.allow).Count -eq 1) "null withdrawn list: nothing removed"
Assert (@(Remove-WithdrawnGrants -Settings $s7 -Withdrawn @()).Count -eq 0 -and @($s7.permissions.allow).Count -eq 1) "empty withdrawn list: nothing removed"

# A non-string withdrawn entry is an error, not text.
$threw = $false
try { [void]@(Remove-WithdrawnGrants -Settings $s7 -Withdrawn @('Bash(git log:*)', 1)) } catch { $threw = $true }
Assert ($threw -and @($s7.permissions.allow).Count -eq 1) "a non-string withdrawn entry throws and removes nothing"

# --- Read-WithdrawnGrants, against the cases shared with load_withdrawn ---

$fixtures = (Get-Content -LiteralPath (Join-Path (Join-Path $PSScriptRoot 'fixtures') 'withdrawn-lists.json') -Raw -Encoding UTF8 | ConvertFrom-Json).cases
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('wg-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    $listPath = Join-Path $scratch 'list.json'
    foreach ($case in $fixtures) {
        [System.IO.File]::WriteAllText($listPath, [string]$case.content, (New-Object System.Text.UTF8Encoding($false)))
        $got = $null; $gotAsk = $null; $threw = $false; $threwAsk = $false
        try { $got = Read-WithdrawnGrants -Path $listPath } catch { $threw = $true }
        try { $gotAsk = Read-WithdrawnGrants -Path $listPath -List ask } catch { $threwAsk = $true }
        if ($case.valid) {
            Assert ((-not $threw) -and (-not $threwAsk) -and $got -is [string[]] -and (Test-SameList $got $case.entries) -and $gotAsk -is [string[]] -and (Test-SameList $gotAsk @($case.askEntries | Where-Object { $null -ne $_ }))) "Read-WithdrawnGrants: $($case.name)"
        }
        else {
            Assert ($threw -and $threwAsk) "Read-WithdrawnGrants: $($case.name)"
        }
    }
    $threw = $false
    try { [void](Read-WithdrawnGrants -Path (Join-Path $scratch 'missing.json')) } catch { $threw = $true }
    Assert $threw "Read-WithdrawnGrants: a missing file throws"
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}

# --- The committed list ---

$committed = Read-WithdrawnGrants -Path (Join-Path (Join-Path $RepoRoot 'standards') 'withdrawn-allow.json')
Assert ($committed.Count -gt 0) "withdrawn-allow.json loads"
$unique = [System.Collections.Generic.HashSet[string]]::new([string[]]$committed, [System.StringComparer]::Ordinal)
Assert ($unique.Count -eq $committed.Count) "withdrawn-allow.json has no duplicates"
$teamAllow = @((Get-Content -LiteralPath (Join-Path (Join-Path $RepoRoot 'standards') 'settings.json') -Raw | ConvertFrom-Json).permissions.allow)
Assert (@($teamAllow | Where-Object { $unique.Contains([string]$_) }).Count -eq 0) "no withdrawn entry is still in the team allow list"
$committedAsk = Read-WithdrawnGrants -Path (Join-Path (Join-Path $RepoRoot 'standards') 'withdrawn-allow.json') -List ask
Assert ($committedAsk.Count -gt 0) "withdrawn-allow.json lists withdrawn ask rules"
$teamAsk = @((Get-Content -LiteralPath (Join-Path (Join-Path $RepoRoot 'standards') 'settings.json') -Raw | ConvertFrom-Json).permissions.ask)
Assert (@($teamAsk | Where-Object { $committedAsk -ccontains $_ }).Count -eq 0) "no withdrawn ask rule is still in the team ask list"
$s8 = '{ "permissions": { "allow": ["Bash(git log:*)", "mcp__azure-devops__wit_work_item", "Bash(dotnet test *)"] } }' | ConvertFrom-Json
$r8 = @(Remove-WithdrawnGrants -Settings $s8 -Withdrawn $committed)
Assert ((Test-SameList $r8 @('Bash(git log:*)', 'mcp__azure-devops__wit_work_item')) -and (Test-SameList $s8.permissions.allow @('Bash(dotnet test *)'))) "committed list strips the old grants and keeps the personal one"

Write-Host "---"
if ($script:fail -gt 0) { Write-Host "FAILED: $script:fail case(s)"; exit 1 }
Write-Host "OK: all Remove-WithdrawnGrants tests pass"; exit 0
