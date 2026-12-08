# Tests for New-WorkingTreePatch, against a throwaway git repository. Run:
#   pwsh -File scripts/test-new-workingtreepatch.ps1
#   powershell -File scripts/test-new-workingtreepatch.ps1
# Exit 0 on pass, 1 on failure.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'New-WorkingTreePatch.ps1')

$script:fail = 0
function Assert($cond, $desc) {
    if ($cond) { Write-Host "  ok: $desc" }
    else { Write-Host "  FAIL: $desc"; $script:fail++ }
}

# Writes $Text and a newline, LF whatever the platform: Set-Content writes CRLF on Windows.
function Write-Lf($Path, $Text) { [System.IO.File]::WriteAllText($Path, "$Text`n") }

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("wtp-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
$savedGlobal = $env:GIT_CONFIG_GLOBAL
$env:GIT_CONFIG_GLOBAL = Join-Path $tmp 'gitconfig'
Write-Lf $env:GIT_CONFIG_GLOBAL "[user]`n`tname = T`n`temail = t@example.com`n[core]`n`tautocrlf = false"
try {
    $repo = Join-Path $tmp 'repo'
    git init -q $repo
    Write-Lf (Join-Path $repo 'a.txt') 'one'
    Write-Lf (Join-Path $repo 'gone.txt') 'bye'
    Write-Lf (Join-Path $repo '.gitignore') 'ignored.txt'
    git -C $repo add -A
    git -C $repo commit -q -m first

    # Case 1: a clean working copy gives an empty patch.
    $patch = Join-Path $tmp 'clean.patch'
    New-WorkingTreePatch -RepoRoot $repo -OutFile $patch
    Assert ((Test-Path -LiteralPath $patch) -and (Get-Item -LiteralPath $patch).Length -eq 0) "a clean working copy gives an empty patch"

    # Case 2: every kind of change is in the patch; ignored files are not.
    Write-Lf (Join-Path $repo 'a.txt') 'one, edited'
    Write-Lf (Join-Path $repo 'staged.txt') 'staged'
    git -C $repo add staged.txt
    Write-Lf (Join-Path $repo 'untracked.txt') 'new'
    Write-Lf (Join-Path $repo 'ignored.txt') 'secret'
    Remove-Item -LiteralPath (Join-Path $repo 'gone.txt')
    [System.IO.File]::WriteAllText((Join-Path $repo 'crlf.txt'), "x`r`ny`r`n")
    git -C $repo config core.autocrlf true
    $statusBefore = (git -C $repo status --porcelain) -join "`n"
    $stagedBefore = (git -C $repo diff --cached --name-only) -join "`n"

    Push-Location $tmp
    try { New-WorkingTreePatch -RepoRoot $repo -OutFile 'full.patch' }
    finally { Pop-Location }
    $patch = Join-Path $tmp 'full.patch'
    Assert (Test-Path -LiteralPath $patch) "a relative -OutFile is written relative to the current location"
    $text = [System.IO.File]::ReadAllText($patch)
    Assert ($text -match '\+one, edited') "an unstaged edit is in the patch"
    Assert ($text -match 'b/staged\.txt') "a staged file is in the patch"
    Assert ($text -match 'b/untracked\.txt') "an untracked file is in the patch"
    Assert ($text -match 'deleted file mode') "a deleted file is in the patch"
    Assert ($text -notmatch 'b/ignored\.txt') "an ignored file is not in the patch"
    Assert ($text -match 'b/crlf\.txt') "the CRLF file is in the patch"
    Assert ($text -notmatch "`r") "CRLF files come out LF under core.autocrlf=true"

    Assert (((git -C $repo status --porcelain) -join "`n") -eq $statusBefore) "the working copy's status is unchanged"
    Assert (((git -C $repo diff --cached --name-only) -join "`n") -eq $stagedBefore) "the repository's own index is unchanged"
    Assert (-not (Test-Path env:GIT_INDEX_FILE)) "GIT_INDEX_FILE is not left set"

    # Case 3: the patch turns HEAD into the working copy.
    $clone = Join-Path $tmp 'clone'
    git clone -q $repo $clone
    git -C $clone apply $patch
    Assert ($LASTEXITCODE -eq 0) "the patch applies to a clone of HEAD"
    Assert ((Get-Content -LiteralPath (Join-Path $clone 'a.txt')) -eq 'one, edited') "the clone gets the edit"
    Assert (Test-Path -LiteralPath (Join-Path $clone 'untracked.txt')) "the clone gets the untracked file"
    Assert (-not (Test-Path -LiteralPath (Join-Path $clone 'gone.txt'))) "the clone loses the deleted file"
    Assert (-not (Test-Path -LiteralPath (Join-Path $clone 'ignored.txt'))) "the clone does not get the ignored file"
    Assert (-not ([System.IO.File]::ReadAllText((Join-Path $clone 'crlf.txt')).Contains("`r"))) "the clone's copy of the CRLF file is LF"

    # Case 4: the user's diff config can't make the patch unreadable to git apply.
    Add-Content -LiteralPath $env:GIT_CONFIG_GLOBAL -Value "[diff]`n`tnoprefix = true`n`tsrcPrefix = x/`n`tdstPrefix = y/`n[diff `"upper`"]`n`ttextconv = tr a-z A-Z"
    Write-Lf (Join-Path $repo '.gitattributes') '*.txt diff=upper'
    $patch = Join-Path $tmp 'config.patch'
    New-WorkingTreePatch -RepoRoot $repo -OutFile $patch
    $text = [System.IO.File]::ReadAllText($patch)
    Assert ($text -match 'diff --git a/a\.txt b/a\.txt') "the patch keeps a/ and b/ prefixes under diff.noprefix and custom prefixes"
    Assert ($text -cmatch '\+one, edited' -and $text -cnotmatch 'ONE, EDITED') "a textconv driver does not change the patch"
    $clone2 = Join-Path $tmp 'clone2'
    git clone -q $repo $clone2
    git -C $clone2 apply $patch
    Assert ($LASTEXITCODE -eq 0) "that patch applies"
    # -Force: on Linux and macOS, PowerShell counts a dotfile as hidden and won't remove it without.
    Remove-Item -LiteralPath (Join-Path $repo '.gitattributes') -Force

    # Case 5: -Base diffs against the commit given, not whatever HEAD has moved to.
    $base = (git -C $repo rev-parse HEAD)
    git -C $repo -c core.safecrlf=false add -A
    git -C $repo commit -q -m second
    Write-Lf (Join-Path $repo 'after.txt') 'later'
    $patch = Join-Path $tmp 'base.patch'
    New-WorkingTreePatch -RepoRoot $repo -OutFile $patch -Base $base
    $clone3 = Join-Path $tmp 'clone3'
    git clone -q $repo $clone3
    git -C $clone3 checkout -q --detach $base
    git -C $clone3 apply $patch
    Assert ($LASTEXITCODE -eq 0) "a patch made with -Base applies to that commit"
    Assert ((Test-Path -LiteralPath (Join-Path $clone3 'after.txt')) -and (Test-Path -LiteralPath (Join-Path $clone3 'untracked.txt'))) "and carries both the later commit and the working copy"

    # Case 6: refusals, with the function's own message.
    $plain = Join-Path $tmp 'plain'
    New-Item -ItemType Directory -Path $plain | Out-Null
    $message = ''
    try { New-WorkingTreePatch -RepoRoot $plain -OutFile (Join-Path $tmp 'x.patch') } catch { $message = $_.Exception.Message }
    Assert ($message -like 'New-WorkingTreePatch: * is not a git repository with the commit*') "a directory that is not a repository throws, saying so"
    $empty = Join-Path $tmp 'empty-repo'
    git init -q $empty
    $message = ''
    try { New-WorkingTreePatch -RepoRoot $empty -OutFile (Join-Path $tmp 'y.patch') } catch { $message = $_.Exception.Message }
    Assert ($message -like 'New-WorkingTreePatch: *') "a repository with no commit throws, saying so"
}
finally {
    $env:GIT_CONFIG_GLOBAL = $savedGlobal
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:fail -gt 0) { Write-Host "$script:fail check(s) failed"; exit 1 }
Write-Host 'all checks passed'
exit 0
