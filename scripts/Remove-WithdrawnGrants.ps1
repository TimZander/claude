# Read the lists of allow and ask entries the team settings file used to hold and
# has since withdrawn (standards/withdrawn-allow.json), and remove them from a
# settings object. Merge-JsonObjects only ever adds, so this is the one step of
# the sync that takes anything away. The PowerShell twins of load_withdrawn and
# drop_withdrawn in scripts/merge_settings.py: both accept exactly the same
# list files (scripts/fixtures/withdrawn-lists.json holds the shared cases).
#
# Dot-source this file to use the functions with no side effects (see
# scripts/test-remove-withdrawngrants.ps1).

# Returns the entries of one list, -List allow (the default) or ask, as a
# [string[]] (possibly empty; an absent "ask" is empty). Assign the result
# directly ($list = Read-WithdrawnGrants ...); wrapping the call in @() nests it.
# Throws when the file cannot be read or is not a JSON object whose "allow" (an
# exact, case-sensitive key) is a list of strings, and whose "ask", when present,
# is one too. Both are checked whichever is asked for, so a half-valid file
# removes nothing. A UTF-8 BOM is accepted.
function Read-WithdrawnGrants {
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [ValidateSet('allow', 'ask')] [string] $List = 'allow'
    )

    $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
    $shapeError = "${Path}: expected a JSON object whose 'allow' (and 'ask', if present) is a list of strings"
    if ($null -eq $text -or $text.TrimStart().StartsWith('[')) { throw $shapeError }
    $data = $text | ConvertFrom-Json -ErrorAction Stop
    if ($data -isnot [System.Management.Automation.PSCustomObject]) { throw $shapeError }
    $lists = @{ allow = $null; ask = [string[]]@() }
    foreach ($name in @('allow', 'ask')) {
        $prop = $data.PSObject.Properties | Where-Object { $_.Name -ceq $name }
        if ($null -eq $prop) {
            if ($name -eq 'allow') { throw $shapeError }
            continue
        }
        if ($prop.Value -isnot [array]) { throw $shapeError }
        foreach ($item in $prop.Value) {
            if ($item -isnot [string]) { throw $shapeError }
        }
        $lists[$name] = [string[]]$prop.Value
    }
    return , [string[]]$lists[$List]
}

# Removes every entry of -Withdrawn from one list, $Settings.permissions.allow
# (the default) or .ask (-List ask); "allow" below stands for the chosen list.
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
    param($Settings, [object[]]$Withdrawn, [ValidateSet('allow', 'ask')] [string] $List = 'allow')

    if ($null -eq $Withdrawn) { return }
    foreach ($entry in $Withdrawn) {
        if ($entry -isnot [string]) { throw "Remove-WithdrawnGrants: -Withdrawn must contain only strings" }
    }
    if ($null -eq $Settings) { return }
    $permissions = $Settings.PSObject.Properties | Where-Object { $_.Name -ceq 'permissions' }
    if ($null -eq $permissions -or $permissions.Value -isnot [System.Management.Automation.PSCustomObject]) { return }
    $listProp = $permissions.Value.PSObject.Properties | Where-Object { $_.Name -ceq $List }
    if ($null -eq $listProp -or $listProp.Value -isnot [array]) { return }

    $drop = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($entry in $Withdrawn) { [void]$drop.Add($entry) }
    $kept = [System.Collections.Generic.List[object]]::new()
    $removed = [System.Collections.Generic.List[string]]::new()
    foreach ($item in $listProp.Value) {
        if ($item -is [string] -and $drop.Contains($item)) { $removed.Add($item) }
        else { $kept.Add($item) }
    }
    if ($removed.Count -gt 0) {
        # ToArray() keeps a one-element or empty list an array for ConvertTo-Json.
        $listProp.Value = $kept.ToArray()
    }
    return $removed.ToArray()
}
