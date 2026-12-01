# Integration test for the settings-sync pipeline (issue #201). Mirrors
# setup-env.ps1's read -> Merge-JsonObjects -> Remove-WithdrawnGrants ->
# ConvertTo-Json -Depth 10 -> Set-Content -> re-read against temp files, using
# the REAL team settings.json and standards/withdrawn-allow.json
# (a single-top-level-key object — the corruption trigger). Guards the file
# round-trip that the in-memory unit test can't reach. Run:
#   pwsh scripts/test-setup-env-integration.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Merge-JsonObjects.ps1')
. (Join-Path $PSScriptRoot 'Remove-WithdrawnGrants.ps1')
$RepoRoot = Split-Path $PSScriptRoot -Parent
$SettingsSource = Join-Path (Join-Path $RepoRoot 'standards') 'settings.json'
$WithdrawnSource = Join-Path (Join-Path $RepoRoot 'standards') 'withdrawn-allow.json'

$script:fail = 0
# Expected counts come from the team file itself. Its allow list is empty by
# policy, so the checks below rest on the ask rules and on allow staying an array.
$TeamFile = Get-Content -Path $SettingsSource -Raw | ConvertFrom-Json
$TeamAllowCount = @($TeamFile.permissions.allow).Count
$TeamAskCount = @($TeamFile.permissions.ask).Count
$EmptyAllow = '"allow":\s*\[\s*\]'

function Chk($cond, $d) { if ($cond) { Write-Host "  ok: $d" } else { Write-Host "  FAIL: $d"; $script:fail++ } }

# Replicate setup-env.ps1's merge+write to a temp target; return the written text.
function Invoke-Sync($userJson) {
    $t = Join-Path ([System.IO.Path]::GetTempPath()) ("itest-" + [guid]::NewGuid().ToString('N') + ".json")
    $userJson | Set-Content -Path $t -Encoding utf8
    $team = Get-Content -Path $SettingsSource -Raw | ConvertFrom-Json
    $existing = Get-Content -Path $t -Raw | ConvertFrom-Json
    $merged = Merge-JsonObjects -Base $team -Override $existing 3>$null
    $withdrawn = @((Get-Content -Path $WithdrawnSource -Raw | ConvertFrom-Json).allow)
    $script:LastRemoved = @(Remove-WithdrawnGrants -Settings $merged -Withdrawn $withdrawn)
    $json = $merged | ConvertTo-Json -Depth 10
    Set-Content -Path $t -Value $json -NoNewline -Encoding utf8
    $raw = Get-Content -Path $t -Raw
    Remove-Item -Force $t
    return $raw
}

# 1. Realistically-corrupted user file: prior garbage key + a single-element deny
#    + personal allow + scalar/plugin prefs.
$raw = Invoke-Sync @'
{
  "permissions garbage key": null,
  "permissions": { "allow": ["Bash(dotnet test *)"], "deny": ["Bash(rm -rf:*)"] },
  "enabledPlugins": { "deep-review@tzander-skills": true },
  "tui": "dark"
}
'@
$back = $raw | ConvertFrom-Json
Chk ($null -ne $back) "written file is valid JSON"
Chk (@($back.PSObject.Properties.Name | Where-Object { $_ -match '\s' }).Count -eq 0) "no whitespace/garbage key in output"
Chk ($back.permissions.allow.Count -eq ($TeamAllowCount + 1)) "allow holds the team entries plus the personal one (count=$($back.permissions.allow.Count))"
Chk (@($back.permissions.ask).Count -eq $TeamAskCount) "team ask rules present (count=$(@($back.permissions.ask).Count))"
Chk ($back.attribution.commit -eq '' -and $back.attribution.pr -eq '') "team attribution (empty commit/pr) carried over"
Chk (@($back.permissions.allow) -contains 'Bash(dotnet test *)') "personal allow entry preserved (union)"
Chk ($raw -match '"deny":\s*\[') "single-element deny stays an ARRAY (not collapsed to scalar)"
Chk ($back.tui -eq 'dark') "scalar pref preserved"
Chk ($back.enabledPlugins.'deep-review@tzander-skills' -eq $true) "enabledPlugins preserved"

# 2. Idempotency: re-syncing an already-synced file is a no-op (no churn).
$raw2 = Invoke-Sync $raw
Chk ($raw2.Trim() -eq $raw.Trim()) "second sync is idempotent (no churn/reorder loop)"

# 3. A null permissions value heals to the team permissions instead of crashing.
$raw3 = Invoke-Sync '{ "permissions": null, "tui": "x" }'
$b3 = $raw3 | ConvertFrom-Json
Chk (@($b3.permissions.ask).Count -eq $TeamAskCount) "null permissions heals to the team ask rules (no crash)"
Chk ($raw3 -match $EmptyAllow) "null permissions heals to an empty allow ARRAY"

# 4. A user file with no permissions key gets every team ask rule and allow [].
$raw4 = Invoke-Sync '{ "tui": "x" }'
$b4 = $raw4 | ConvertFrom-Json
Chk (@($b4.permissions.ask).Count -eq $TeamAskCount) "missing permissions gets every team ask rule"
Chk ($raw4 -match $EmptyAllow) "missing permissions gets allow as an empty ARRAY (not null or dropped)"

# 5. A file synced before the allow list was withdrawn loses exactly those
#    grants, keeps the personal one, gains the ask rules, and re-syncs without churn.
$raw5 = Invoke-Sync '{ "permissions": { "allow": ["Bash(git log:*)", "Bash(dotnet test *)", "Bash(gh pr view:*)", "mcp__azure-devops__wit_work_item"] } }'
$b5 = $raw5 | ConvertFrom-Json
Chk ($script:LastRemoved.Count -eq 3) "the three old team grants are removed (count=$($script:LastRemoved.Count))"
Chk (@($b5.permissions.allow).Count -eq 1 -and $b5.permissions.allow[0] -eq 'Bash(dotnet test *)') "the personal allow entry is kept"
Chk ($raw5 -match '"allow":\s*\[') "the one remaining allow entry stays an ARRAY"
Chk (@($b5.permissions.ask).Count -eq $TeamAskCount) "old-grant file gains every team ask rule"
$raw5b = Invoke-Sync $raw5
Chk ($raw5b.Trim() -eq $raw5.Trim() -and $script:LastRemoved.Count -eq 0) "old-grant file re-syncs idempotently, removing nothing"

Write-Host "---"
if ($script:fail -gt 0) { Write-Host "INTEGRATION FAILED: $script:fail check(s)"; exit 1 }
Write-Host "OK: full sync pipeline is correct, non-lossy, and idempotent"; exit 0
