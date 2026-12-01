# Remove allow entries the team settings file used to grant and has since
# withdrawn (standards/withdrawn-allow.json). Merge-JsonObjects only ever adds,
# so this is the one step of the sync that takes anything away. The PowerShell
# twin of drop_withdrawn in scripts/merge_settings.py.
#
# Dot-source this file to use Remove-WithdrawnGrants with no side effects
# (see scripts/test-remove-withdrawngrants.ps1).
#
#  - The match is exact and case-sensitive (Ordinal), like the merge's dedup, so
#    a personal entry that differs by one character is kept.
#  - $Settings is modified in place: permissions.allow is replaced with the kept
#    entries. Anything other than an array at permissions.allow is left alone.
#  - Writes the removed entries to the pipeline, in the order they appeared.
#    Collect them with @(...): a single removal arrives as one string, and none
#    as nothing, so only @() gives a dependable array and .Count.

function Remove-WithdrawnGrants {
    param($Settings, [string[]]$Withdrawn)

    if ($null -eq $Settings -or $null -eq $Withdrawn) { return }
    $permissions = $Settings.PSObject.Properties | Where-Object { $_.Name -eq 'permissions' }
    if ($null -eq $permissions -or $permissions.Value -isnot [System.Management.Automation.PSCustomObject]) { return }
    $allowProp = $permissions.Value.PSObject.Properties | Where-Object { $_.Name -eq 'allow' }
    if ($null -eq $allowProp -or $null -eq $allowProp.Value -or
        $allowProp.Value -isnot [System.Collections.IEnumerable] -or $allowProp.Value -is [string]) {
        return
    }

    $drop = [System.Collections.Generic.HashSet[string]]::new([string[]]$Withdrawn, [System.StringComparer]::Ordinal)
    $kept = [System.Collections.Generic.List[object]]::new()
    $removed = [System.Collections.Generic.List[string]]::new()
    foreach ($item in @($allowProp.Value)) {
        if ($item -is [string] -and $drop.Contains($item)) { $removed.Add($item) }
        else { $kept.Add($item) }
    }
    if ($removed.Count -gt 0) {
        # ToArray() keeps a one-element or empty list an array for ConvertTo-Json.
        $permissions.Value.allow = $kept.ToArray()
    }
    return $removed.ToArray()
}
