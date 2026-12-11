# Tests for Invoke-TestsInWsl.ps1, with wsl.exe replaced by a PowerShell function (a function
# wins over an executable of the same name) that records each call. The script under test runs
# from a copy inside a throwaway repository, so git sees that repository. Run:
#   pwsh -File scripts/test-invoke-testsinwsl.ps1
#   powershell -File scripts/test-invoke-testsinwsl.ps1
# Exit 0 on pass, 1 on failure.
$ErrorActionPreference = 'Stop'

$script:fail = 0
function Assert($cond, $desc) {
    if ($cond) { Write-Host "  ok: $desc" }
    else { Write-Host "  FAIL: $desc"; $script:fail++ }
}
function Write-Lf($Path, $Text) { [System.IO.File]::WriteAllText($Path, "$Text`n") }

# The stub. Paths come back as /w/<the Windows path with forward slashes>.
$global:WslCalls = @()
$global:WslPatchText = ''
$global:SyncExit = 0
$global:RunExit = 0
function global:wsl.exe {
    $line = $args -join ' '
    $global:WslCalls += $line
    $global:LASTEXITCODE = 0
    if ($args -contains 'wslpath') { return '/w/' + ($args[-1] -replace '\\', '/') }
    if ($args -contains 'pwd') { return '/home/u' }
    if ($line -like '*wsl-sync.sh*') {
        $global:WslPatchText = [System.IO.File]::ReadAllText(($args[-1] -replace '^/w/', ''))
        $global:LASTEXITCODE = $global:SyncExit
        return
    }
    if ($line -like '*run-all-tests.sh*') { $global:LASTEXITCODE = $global:RunExit; return }
    $global:LASTEXITCODE = 99
}

# Runs $Run, a call of the script under test written as a user would type it; returns its exit
# code and host output. (Splatting an array would pass `-Name` as a value, not a parameter.)
function Invoke-Sut {
    param([scriptblock] $Run)
    $global:WslCalls = @()
    $global:WslPatchText = ''
    $global:LASTEXITCODE = 0
    $out = & $Run 6>&1 | Out-String
    return @{ Code = $global:LASTEXITCODE; Out = $out }
}
function Get-Call($pattern) { @($global:WslCalls | Where-Object { $_ -like $pattern })[0] }

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('inwsl-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmp | Out-Null
$savedGlobal = $env:GIT_CONFIG_GLOBAL
$env:GIT_CONFIG_GLOBAL = Join-Path $tmp 'gitconfig'
Write-Lf $env:GIT_CONFIG_GLOBAL "[user]`n`tname = T`n`temail = t@example.com"
try {
    $repo = Join-Path $tmp 'repo'
    git init -q $repo
    New-Item -ItemType Directory -Path (Join-Path $repo 'scripts') | Out-Null
    foreach ($f in 'Invoke-TestsInWsl.ps1', 'New-WorkingTreePatch.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $f) -Destination (Join-Path (Join-Path $repo 'scripts') $f)
    }
    git -C $repo add -A
    git -C $repo commit -q -m first
    $head = (git -C $repo rev-parse HEAD)
    $sut = Join-Path (Join-Path $repo 'scripts') 'Invoke-TestsInWsl.ps1'
    Write-Lf (Join-Path $repo 'new.txt') 'working copy'

    # Case 1: names without -Tests, and what the sync is given.
    $r = Invoke-Sut { & $sut -SkipWindowsPowerShell sdd-smoke ci-smoke }
    Assert ($r.Code -eq 0) "a passing run exits 0"
    Assert ((Get-Call '*run-all-tests.sh*') -like '*run-all-tests.sh sdd-smoke ci-smoke') "test names given without -Tests all reach run-all-tests.sh"
    $sync = Get-Call '*wsl-sync.sh*'
    Assert ($sync -like "*wsl-sync.sh /w/*/repo/.git $head /home/u/.cache/run-all-tests/repo-* *") "the sync gets the common git directory, HEAD's SHA and a per-checkout clone"
    Assert ($sync -match '/home/u/\.cache/run-all-tests/repo-[0-9a-f]{8} ') "the default clone name carries an 8-digit hash of the checkout's path"
    Assert ($global:WslPatchText -match 'b/new\.txt') "the patch carries the working copy's untracked file"
    Assert ((Get-Call '*run-all-tests.sh*') -like '--cd /home/u/.cache/run-all-tests/repo-* -e bash scripts/run-all-tests.sh*') "the tests run in the clone"
    Assert ($r.Out -match 'Skipping the Windows PowerShell 5.1 tests') "names skip the 5.1 step"
    Assert ((Get-Call '-d *') -eq $null) "no distribution is named unless -Distro is given"
    $r = Invoke-Sut { & $sut -Tests a, b -SkipWindowsPowerShell }
    Assert ((Get-Call '*run-all-tests.sh*') -like '*run-all-tests.sh a b') "-Tests takes a list too"

    # Case 2: exit codes.
    $global:RunExit = 1
    $r = Invoke-Sut { & $sut -SkipWindowsPowerShell }
    Assert ($r.Code -eq 1) "a failing test run exits 1"
    $global:RunExit = 2
    $r = Invoke-Sut { & $sut nope }
    Assert ($r.Code -eq 2) "a refused test name exits 2"
    Assert ($r.Out -match 'were not run') "and says the 5.1 tests were not run"
    $global:RunExit = 0
    $global:SyncExit = 1
    $r = Invoke-Sut { & $sut -SkipWindowsPowerShell }
    Assert ($r.Code -eq 1) "a failed sync exits 1"
    Assert ((Get-Call '*run-all-tests.sh*') -eq $null) "and runs no tests"
    $global:SyncExit = 0

    # Case 3: -Distro and -CloneDir.
    $r = Invoke-Sut { & $sut -SkipWindowsPowerShell -Distro Other -CloneDir /tmp/c }
    Assert ($r.Code -eq 0) "-Distro and an absolute -CloneDir run"
    Assert (@($global:WslCalls | Where-Object { $_ -notlike '-d Other *' }).Count -eq 0) "every wsl.exe call names the distribution"
    Assert ((Get-Call '*wsl-sync.sh*') -like '* /tmp/c /w/*') "the clone given is used"
    $r = Invoke-Sut { & $sut -SkipWindowsPowerShell -CloneDir '~/c' }
    Assert ($r.Code -eq 2) "a -CloneDir that is not absolute exits 2"
    Assert ((Get-Call '*wsl-sync.sh*') -eq $null) "before syncing anything"

    # Case 4: a linked worktree syncs from the common git directory, at the worktree's commit.
    $wt = Join-Path $tmp 'wt'
    git -C $repo worktree add -q --detach $wt
    Write-Lf (Join-Path $wt 'w.txt') 'in the worktree'
    git -C $wt add w.txt
    git -C $wt commit -q -m in-worktree
    $wtHead = (git -C $wt rev-parse HEAD)
    $wtSut = Join-Path (Join-Path $wt 'scripts') 'Invoke-TestsInWsl.ps1'
    $r = Invoke-Sut { & $wtSut -SkipWindowsPowerShell }
    Assert ($r.Code -eq 0) "a worktree run exits 0"
    Assert ((Get-Call '*wsl-sync.sh*') -like "*/wt/scripts/wsl-sync.sh /w/*/repo/.git $wtHead *") "a worktree syncs its own commit from the main repository's git directory"
    Assert ((Get-Call '*wsl-sync.sh*') -match '/run-all-tests/wt-[0-9a-f]{8} ') "and gets its own clone"
    # WSL's git can't follow the worktree's .git file (a Windows path), so the sync must not start
    # in the worktree, where wsl.exe would otherwise put it.
    Assert ((Get-Call '*wsl-sync.sh*') -like '--cd / -e bash *') "the sync starts at /, outside the worktree"
}
finally {
    $env:GIT_CONFIG_GLOBAL = $savedGlobal
    Remove-Item -Path function:global:wsl.exe -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:fail -gt 0) { Write-Host "$script:fail check(s) failed"; exit 1 }
Write-Host 'all checks passed'
exit 0
