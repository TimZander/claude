# Integration test for the settings-sync step (issue #201): runs the real
# Sync-TeamSettings (scripts/Sync-TeamSettings.ps1, which setup-env.ps1 calls)
# against temp files, using the REAL team settings.json and
# standards/withdrawn-allow.json (a single-top-level-key object - the
# corruption trigger). Guards the file round-trip that the in-memory unit tests
# can't reach. Run:
#   pwsh scripts/test-setup-env-integration.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Sync-TeamSettings.ps1')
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

# Run Sync-TeamSettings on a temp target holding $userJson (none when $null).
# Returns the written text; sets $script:Complete (the return value),
# $script:Output (host lines, in order) and $script:Backup (the .bak text, or $null).
function Invoke-Sync($userJson, $WithdrawnPath = $WithdrawnSource) {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("itest-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $t = Join-Path $dir 'settings.json'
        if ($null -ne $userJson) { $userJson | Set-Content -Path $t -Encoding utf8 }
        $records = @(Sync-TeamSettings -SettingsSource $SettingsSource -WithdrawnSource $WithdrawnPath -SettingsTarget $t 3>&1 6>&1)
        $script:Complete = @($records | Where-Object { $_ -is [bool] })[-1]
        $script:Output = @($records | Where-Object { $_ -isnot [bool] } | ForEach-Object { "$_" })
        $bak = "$t.team-sync.bak"
        $script:Backup = if (Test-Path $bak) { Get-Content -Path $bak -Raw } else { $null }
        return (Get-Content -Path $t -Raw)
    }
    finally {
        Remove-Item -LiteralPath $dir -Recurse -Force
    }
}
function Get-Removed { @($script:Output | Where-Object { $_ -like 'removed withdrawn team grant: *' } | ForEach-Object { $_.Substring(30) }) }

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
#    grants, keeps the personal one, gains the ask rules, keeps a backup, and
#    re-syncs without churn.
$old5 = '{ "permissions": { "allow": ["Bash(git log:*)", "Bash(dotnet test *)", "Bash(gh pr view:*)", "mcp__azure-devops__wit_work_item"] } }'
$raw5 = Invoke-Sync $old5
$b5 = $raw5 | ConvertFrom-Json
$removed5 = Get-Removed
Chk ($script:Complete -eq $true) "old-grant sync reports complete"
Chk ($removed5.Count -eq 3 -and $removed5[0] -ceq 'Bash(git log:*)' -and $removed5[1] -ceq 'Bash(gh pr view:*)' -and $removed5[2] -ceq 'mcp__azure-devops__wit_work_item') "the three old team grants are removed, reported in file order"
Chk (@($b5.permissions.allow).Count -eq 1 -and $b5.permissions.allow[0] -ceq 'Bash(dotnet test *)') "the personal allow entry is kept"
Chk ($raw5 -match '"allow":\s*\[') "the one remaining allow entry stays an ARRAY"
Chk (@($b5.permissions.ask).Count -eq $TeamAskCount) "old-grant file gains every team ask rule"
Chk ($null -ne $script:Backup -and $script:Backup.Trim() -ceq $old5) "the previous file is kept as settings.json.team-sync.bak"
$mergedAt = [array]::FindIndex([string[]]$script:Output, [Predicate[string]]{ param($x) $x -like 'Merged team settings into *' })
$firstRemovedAt = [array]::FindIndex([string[]]$script:Output, [Predicate[string]]{ param($x) $x -like 'removed withdrawn team grant: *' })
Chk ($mergedAt -ge 0 -and $firstRemovedAt -gt $mergedAt) "removals are reported after the write"
$KeepHint = 'To keep a grant as your own rule, re-add it as an exact command, e.g. Bash(git log --oneline -20). A trailing * would also allow flags that write files, such as --output, and an allow rule skips the auto-mode classifier.'
Chk (@($script:Output | Where-Object { $_ -ceq $KeepHint }).Count -eq 1) "the keep-it hint is printed once"
$raw5b = Invoke-Sync $raw5
Chk ($raw5b.Trim() -ceq $raw5.Trim() -and (Get-Removed).Count -eq 0 -and $null -eq $script:Backup) "old-grant file re-syncs idempotently: nothing removed, no backup"

# 5c. A file synced before the ask rules were withdrawn loses exactly those, in
#     the same run as the old allow entries, and keeps every other ask rule.
$raw5c = Invoke-Sync '{ "permissions": { "allow": ["Bash(git log:*)"], "ask": ["Bash(git *--no-index*)", "Bash(git *push *--force*)", "Bash(mine *)"] } }'
$b5c = $raw5c | ConvertFrom-Json
$ask5c = @($b5c.permissions.ask)
Chk ($script:Complete -eq $true -and $ask5c.Count -eq ($TeamAskCount + 1) -and $ask5c -ccontains 'Bash(mine *)') "the withdrawn ask rule goes; team and personal ask rules stay"
Chk ($raw5c -match $EmptyAllow) "the old allow entry goes in the same run"
Chk (@($script:Output | Where-Object { $_ -ceq $KeepHint }).Count -eq 1) "the keep-it hint is printed when allow and ask entries go together"

# 5d. The committed list removes every withdrawn ask rule and nothing else, reports
#     them in file order after the write, and re-syncs without churn.
$list5d = Get-Content -LiteralPath $WithdrawnSource -Raw | ConvertFrom-Json
$user5d = [PSCustomObject]@{ permissions = [PSCustomObject]@{
    allow = @($list5d.ask[0]); ask = @($list5d.ask) + @($TeamFile.permissions.ask) + @('Bash(mine *)') } }
$raw5d = Invoke-Sync ($user5d | ConvertTo-Json -Depth 10)
$b5d = $raw5d | ConvertFrom-Json
$askLines5d = @($script:Output | Where-Object { $_ -like 'removed withdrawn team ask rule: *' } | ForEach-Object { $_.Substring(33) })
Chk ((@($b5d.permissions.ask) -join '|') -ceq ((@($TeamFile.permissions.ask) + 'Bash(mine *)') -join '|')) "every withdrawn ask rule goes; team and personal rules stay"
Chk (@($b5d.permissions.allow).Count -eq 1 -and $b5d.permissions.allow[0] -ceq $list5d.ask[0]) "an allow entry with a withdrawn ask rule's text is kept"
Chk (($askLines5d -join '|') -ceq (@($list5d.ask) -join '|')) "every removed ask rule is reported, in file order"
$mergedAt5d = [array]::FindIndex([string[]]$script:Output, [Predicate[string]]{ param($x) $x -like 'Merged team settings into *' })
$firstAsk5d = [array]::FindIndex([string[]]$script:Output, [Predicate[string]]{ param($x) $x -like 'removed withdrawn team ask rule: *' })
Chk ($mergedAt5d -ge 0 -and $firstAsk5d -gt $mergedAt5d) "ask removals are reported after the write"
Chk (@($script:Output | Where-Object { $_ -ceq $KeepHint }).Count -eq 0) "a removed ask rule alone prints no hint about allow entries"
$raw5e = Invoke-Sync $raw5d
Chk ($raw5e.Trim() -ceq $raw5d.Trim() -and $null -eq $script:Backup) "a second sync after ask removals changes nothing"

# 6. A missing or malformed withdrawn list never blocks the merge: the ask rules
#    still arrive, nothing is removed, and the sync reports incomplete.
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("itest-list-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    $badList = Join-Path $scratch 'bad.json'
    Set-Content -Path $badList -Value '{"allow": "Bash(git log:*)"}' -Encoding utf8
    foreach ($case in @(@{ Name = 'missing'; Path = (Join-Path $scratch 'missing.json') }, @{ Name = 'malformed'; Path = $badList })) {
        $raw6 = Invoke-Sync '{ "permissions": { "allow": ["Bash(git log:*)"] } }' $case.Path
        $b6 = $raw6 | ConvertFrom-Json
        Chk ($script:Complete -eq $false) "$($case.Name) withdrawn list: sync reports incomplete"
        Chk (@($b6.permissions.ask).Count -eq $TeamAskCount) "$($case.Name) withdrawn list: every team ask rule still arrives"
        Chk (@($b6.permissions.allow) -ccontains 'Bash(git log:*)') "$($case.Name) withdrawn list: nothing is removed"
        Chk (@($script:Output | Where-Object { $_ -like 'could not read the withdrawn-grants list*' }).Count -eq 1) "$($case.Name) withdrawn list: one warning names the list"
    }
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}

# 7. No settings file yet: the team file is copied in.
$raw7 = Invoke-Sync $null
Chk ($script:Complete -eq $true -and $raw7.Trim() -ceq (Get-Content -Path $SettingsSource -Raw).Trim()) "no settings file: the team file is copied in"

Write-Host "---"
if ($script:fail -gt 0) { Write-Host "INTEGRATION FAILED: $script:fail check(s)"; exit 1 }
Write-Host "OK: full sync pipeline is correct, non-lossy, and idempotent"; exit 0
