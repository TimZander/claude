# Read the list of allow entries the team settings file used to grant and has
# since withdrawn (standards/withdrawn-allow.json), and remove them from a
# settings object. Merge-JsonObjects only ever adds, so this is the one step of
# the sync that takes anything away. The PowerShell twins of load_withdrawn and
# drop_withdrawn in scripts/merge_settings.py: both accept exactly the same
# list files (scripts/fixtures/withdrawn-lists.json holds the shared cases).
#
# Dot-source this file to use the functions with no side effects (see
# scripts/test-remove-withdrawngrants.ps1).

# Returns the list's entries as a [string[]] (possibly empty). Assign the result
# directly ($list = Read-WithdrawnGrants ...); wrapping the call in @() nests it.
# Throws when the file cannot be read or is not a JSON object whose "allow" (an
# exact, case-sensitive key) is a list of strings. A UTF-8 BOM is accepted.
function Read-WithdrawnGrants {
    param([Parameter(Mandatory = $true)] [string] $Path)

    $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
    $shapeError = "${Path}: expected a JSON object whose 'allow' is a list of strings"
    if ($null -eq $text -or $text.TrimStart().StartsWith('[')) { throw $shapeError }
    $data = $text | ConvertFrom-Json -ErrorAction Stop
    if ($data -isnot [System.Management.Automation.PSCustomObject]) { throw $shapeError }
    $allowProp = $data.PSObject.Properties | Where-Object { $_.Name -ceq 'allow' }
    if ($null -eq $allowProp -or $allowProp.Value -isnot [array]) { throw $shapeError }
    foreach ($item in $allowProp.Value) {
        if ($item -isnot [string]) { throw $shapeError }
    }
    return , [string[]]$allowProp.Value
}

# Removes every entry of -Withdrawn from $Settings.permissions.allow.
#  - The match is exact and case-sensitive (Ordinal), like the merge's dedup, so
#    a personal entry that differs by one character is kept; every copy of a
#    withdrawn entry goes. Non-string items in allow stay where they are. The
#    "permissions" and "allow" keys are matched case-sensitively too.
#  - $Settings is modified in place: permissions.allow is replaced with the kept
#    entries. If permissions.allow is not a list, nothing is removed.
#  - -Withdrawn must hold only strings (Read-WithdrawnGrants guarantees it);
#    anything else throws rather than being coerced to text.
#  - Writes the removed entries to the pipeline, in the order they appeared.
#    Collect them with @(...): a single removal arrives as one string, and none
#    as nothing, so only @() gives a dependable array and .Count.
function Remove-WithdrawnGrants {
    param($Settings, [object[]]$Withdrawn)

    if ($null -eq $Withdrawn) { return }
    foreach ($entry in $Withdrawn) {
        if ($entry -isnot [string]) { throw "Remove-WithdrawnGrants: -Withdrawn must contain only strings" }
    }
    if ($null -eq $Settings) { return }
    $permissions = $Settings.PSObject.Properties | Where-Object { $_.Name -ceq 'permissions' }
    if ($null -eq $permissions -or $permissions.Value -isnot [System.Management.Automation.PSCustomObject]) { return }
    $allowProp = $permissions.Value.PSObject.Properties | Where-Object { $_.Name -ceq 'allow' }
    if ($null -eq $allowProp -or $allowProp.Value -isnot [array]) { return }

    $drop = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($entry in $Withdrawn) { [void]$drop.Add($entry) }
    $kept = [System.Collections.Generic.List[object]]::new()
    $removed = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $allowProp.Value) {
        if ($item -is [string] -and $drop.Contains($item)) { $removed.Add($item) }
        else { $kept.Add($item) }
    }
    if ($removed.Count -gt 0) {
        # ToArray() keeps a one-element or empty list an array for ConvertTo-Json.
        $allowProp.Value = $kept.ToArray()
    }
    return $removed.ToArray()
}
