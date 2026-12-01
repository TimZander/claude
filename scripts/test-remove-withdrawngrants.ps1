# Unit tests for Remove-WithdrawnGrants (scripts/Remove-WithdrawnGrants.ps1).
# Runs under Windows PowerShell 5.1 and PowerShell 7:
#   powershell -File scripts/test-remove-withdrawngrants.ps1
# Exit 0 on pass, 1 on failure.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Remove-WithdrawnGrants.ps1')

$script:fail = 0
function Assert($cond, $desc) {
    if ($cond) { Write-Host "  ok: $desc" }
    else { Write-Host "  FAIL: $desc"; $script:fail++ }
}

$withdrawn = @('Bash(git log:*)', 'Bash(gh pr view:*)')

# Case 1: withdrawn entries go, the personal one stays, removals come back in order.
$s = '{ "permissions": { "allow": ["Bash(dotnet test *)", "Bash(git log:*)", "Bash(gh pr view:*)"] }, "tui": "x" }' | ConvertFrom-Json
$removed = @(Remove-WithdrawnGrants -Settings $s -Withdrawn $withdrawn)
Assert ($removed.Count -eq 2 -and $removed[0] -eq 'Bash(git log:*)' -and $removed[1] -eq 'Bash(gh pr view:*)') "removed entries reported in file order"
Assert (@($s.permissions.allow).Count -eq 1 -and $s.permissions.allow[0] -eq 'Bash(dotnet test *)') "personal entry kept"
Assert ($s.tui -eq 'x') "unrelated keys survive"
# A one-element allow must still serialize as an array, not a bare string.
Assert (($s | ConvertTo-Json -Depth 10) -match '"allow":\s*\[') "one remaining entry still serializes as an ARRAY"

# Case 2: a second pass removes nothing.
$again = @(Remove-WithdrawnGrants -Settings $s -Withdrawn $withdrawn)
Assert ($again.Count -eq 0) "second pass removes nothing (idempotent)"

# Case 3: removing every entry leaves an empty array, not null or a dropped key.
$s3 = '{ "permissions": { "allow": ["Bash(git log:*)"] } }' | ConvertFrom-Json
$r3 = @(Remove-WithdrawnGrants -Settings $s3 -Withdrawn $withdrawn)
Assert ($r3.Count -eq 1 -and $r3[0] -eq 'Bash(git log:*)') "a single removal comes back as one string, not unwrapped characters"
Assert (($s3 | ConvertTo-Json -Depth 10) -match '"allow":\s*\[\s*\]') "allow emptied to [] (not null or dropped)"

# Case 4: the match is exact and case-sensitive.
$s4 = '{ "permissions": { "allow": ["bash(git log:*)", "Bash(git log:* )", "Bash(GIT LOG:*)"] } }' | ConvertFrom-Json
$r4 = @(Remove-WithdrawnGrants -Settings $s4 -Withdrawn $withdrawn)
Assert ($r4.Count -eq 0 -and @($s4.permissions.allow).Count -eq 3) "near-miss entries (case, spacing) are kept"

# Case 5: ask and deny rules with the same text are never touched.
$s5 = '{ "permissions": { "allow": [], "ask": ["Bash(git log:*)"], "deny": ["Bash(gh pr view:*)"] } }' | ConvertFrom-Json
$r5 = @(Remove-WithdrawnGrants -Settings $s5 -Withdrawn $withdrawn)
Assert ($r5.Count -eq 0 -and @($s5.permissions.ask).Count -eq 1 -and @($s5.permissions.deny).Count -eq 1) "ask and deny rules untouched"

# Case 6: shapes with nothing to remove are left alone and never throw.
foreach ($json in @('{ "tui": "x" }', '{ "permissions": null }', '{ "permissions": { "allow": null } }',
                    '{ "permissions": { "allow": "Bash(git log:*)" } }', '{ "permissions": { "deny": ["x"] } }')) {
    $o = $json | ConvertFrom-Json
    $before = $o | ConvertTo-Json -Depth 10
    $r = @(Remove-WithdrawnGrants -Settings $o -Withdrawn $withdrawn)
    Assert ($r.Count -eq 0 -and ($o | ConvertTo-Json -Depth 10) -eq $before) "left alone: $json"
}
Assert (@(Remove-WithdrawnGrants -Settings $null -Withdrawn $withdrawn).Count -eq 0) "null settings: nothing removed"

# Case 7: the committed list loads as strings and removes the 2026-11 grants.
$committed = @((Get-Content -Path (Join-Path (Join-Path (Split-Path $PSScriptRoot -Parent) 'standards') 'withdrawn-allow.json') -Raw | ConvertFrom-Json).allow)
Assert ($committed.Count -gt 0 -and @($committed | Where-Object { $_ -isnot [string] }).Count -eq 0) "withdrawn-allow.json loads as a list of strings"
$s7 = '{ "permissions": { "allow": ["Bash(git log:*)", "mcp__azure-devops__wit_work_item", "Bash(dotnet test *)"] } }' | ConvertFrom-Json
$r7 = @(Remove-WithdrawnGrants -Settings $s7 -Withdrawn $committed)
Assert ($r7.Count -eq 2 -and @($s7.permissions.allow).Count -eq 1) "committed list strips old grants and keeps the personal one"

Write-Host "---"
if ($script:fail -gt 0) { Write-Host "FAILED: $script:fail case(s)"; exit 1 }
Write-Host "OK: all Remove-WithdrawnGrants tests pass"; exit 0
