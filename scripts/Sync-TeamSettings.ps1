# Merges the team settings into the developer's settings.json, then removes
# the allow and ask entries the team has withdrawn. Dot-sourced by setup-env.ps1
# and by the tests (scripts/test-setup-env-integration.ps1). The bash twin is
# scripts/sync-settings.sh, and the two must behave the same.
#
# - No target yet: the team file is copied in as the target.
# - Otherwise Merge-JsonObjects merges (team = base, the developer's values
#   win, arrays are unioned) and Remove-WithdrawnGrants drops the withdrawn
#   entries.
# - A withdrawn list that is missing or malformed never blocks the merge: the
#   team ask rules are still written, nothing is removed, and the function
#   returns $false.
# - Before an update the previous file is copied to <target>.team-sync.bak.
# - Removals are reported only after the write succeeds.
#
# Returns $true when the sync is complete (written or already current), and
# $false when it is incomplete (reported with Write-Warning). Throws only on a
# missing or unparsable target or team file.

. (Join-Path $PSScriptRoot 'Merge-JsonObjects.ps1')
. (Join-Path $PSScriptRoot 'Remove-WithdrawnGrants.ps1')

function Sync-TeamSettings {
    param(
        [Parameter(Mandatory = $true)] [string] $SettingsSource,
        [Parameter(Mandatory = $true)] [string] $WithdrawnSource,
        [Parameter(Mandatory = $true)] [string] $SettingsTarget
    )

    if (-not (Test-Path -LiteralPath $SettingsSource)) {
        Write-Host "No team settings file at $SettingsSource - skipping settings sync."
        return $true
    }
    if (-not (Test-Path -LiteralPath $SettingsTarget)) {
        Copy-Item -LiteralPath $SettingsSource -Destination $SettingsTarget
        Write-Host "Created $SettingsTarget with team settings."
        return $true
    }

    $team = Get-Content -LiteralPath $SettingsSource -Raw | ConvertFrom-Json
    $existingJson = Get-Content -LiteralPath $SettingsTarget -Raw
    $merged = Merge-JsonObjects -Base $team -Override ($existingJson | ConvertFrom-Json)

    $complete = $true
    $removed = @()
    $removedAsk = @()
    try {
        $withdrawn = Read-WithdrawnGrants -Path $WithdrawnSource
        $withdrawnAsk = Read-WithdrawnGrants -Path $WithdrawnSource -List ask
        $removed = @(Remove-WithdrawnGrants -Settings $merged -Withdrawn $withdrawn)
        $removedAsk = @(Remove-WithdrawnGrants -Settings $merged -Withdrawn $withdrawnAsk -List ask)
    }
    catch {
        $complete = $false
        Write-Warning ("could not read the withdrawn-grants list ($($_.Exception.Message)). " +
            'The team settings were merged, but no withdrawn entry was removed.')
    }

    $mergedJson = $merged | ConvertTo-Json -Depth 10
    if ($mergedJson.Trim() -ceq ([string]$existingJson).Trim()) {
        Write-Host "Settings in $SettingsTarget are already up to date."
    }
    else {
        Copy-Item -LiteralPath $SettingsTarget -Destination "$SettingsTarget.team-sync.bak" -Force
        Set-Content -LiteralPath $SettingsTarget -Value $mergedJson -NoNewline -Encoding utf8
        Write-Host "Merged team settings into $SettingsTarget (previous version: $SettingsTarget.team-sync.bak)."
    }
    foreach ($rule in $removed) {
        Write-Host "removed withdrawn team grant: $rule"
    }
    foreach ($rule in $removedAsk) {
        Write-Host "removed withdrawn team ask rule: $rule"
    }
    if ($removed.Count -gt 0) {
        # The same text as KEEP_HINT in merge_settings.py; a test compares them.
        Write-Host 'To keep a grant as your own rule, re-add it as an exact command, e.g. Bash(git log --oneline -20). A trailing * would also allow flags that write files, such as --output, and an allow rule skips the auto-mode classifier.'
    }
    return $complete
}
