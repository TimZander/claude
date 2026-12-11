<#
.SYNOPSIS
    Runs this repository's tests inside WSL, then the Windows PowerShell 5.1 tests on Windows.

.DESCRIPTION
    On Windows, Git Bash starts every process slowly, and endpoint security adds to it, so the
    bash test suites take many times longer than in CI. This runs them in WSL instead:

    1. Notes the checkout's HEAD commit, and writes a patch from that commit to your working
       copy (staged, unstaged and untracked changes; not ignored files) with
       New-WorkingTreePatch. Your index and files are not touched.
    2. In WSL, brings a clone on WSL's own filesystem to that commit plus the patch
       (scripts/wsl-sync.sh). It reads the repository's common git directory, so a linked
       worktree works too. With core.autocrlf=true (Git for Windows' default) the clone is LF,
       as CI sees the repository.
    3. In the clone, runs scripts/run-all-tests.sh: every test in scripts/all-tests.txt, with
       git isolated from your global config and hooks.
    4. Back on Windows, runs the tests CI runs under Windows PowerShell 5.1, which WSL cannot
       run, from your checkout.

    Needs WSL with git 2.32 or later and bash; tests needing python3, node, node 22, pwsh, Pillow
    or python3-venv are skipped, and named, when WSL lacks them. WSL's bash starts as a plain,
    non-login shell, so tools that only your .profile or .bashrc puts on PATH (nvm's node, say,
    or ~/.local/bin) are not found; install them where /usr/bin or /usr/local/bin has them, or
    link them there. Not repeated here: the steps CI
    runs under Git Bash and PowerShell 7 on Windows (start-work, sdd's npm-scripts area, and the
    Windows job of test-setup-env.yml). CI covers those.

.PARAMETER Tests
    Names from scripts/all-tests.txt to run instead of all of them; also accepted without the
    parameter name. Giving names skips step 4.

.PARAMETER Distro
    The WSL distribution. Default: WSL's default distribution.

.PARAMETER CloneDir
    The clone's absolute path inside WSL. Default: ~/.cache/run-all-tests/<folder>-<hash>, one per
    checkout. It must be empty, absent, or a clone wsl-sync.sh made: everything in it is
    discarded on each run.

.PARAMETER SkipWindowsPowerShell
    Skips step 4.

.EXAMPLE
    .\scripts\Invoke-TestsInWsl.ps1

.EXAMPLE
    .\scripts\Invoke-TestsInWsl.ps1 sdd-smoke ci-smoke
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0, ValueFromRemainingArguments)] [string[]] $Tests = @(),
    [string] $Distro,
    [string] $CloneDir,
    [switch] $SkipWindowsPowerShell
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'New-WorkingTreePatch.ps1')

# The tests the workflows run with `shell: powershell` (Windows PowerShell 5.1).
# scripts/test_run-all-tests.sh fails when this list and .github/workflows/ disagree.
$WindowsPowerShellTests = @(
    'scripts/test-sync-teamstandards.ps1',
    'scripts/test-merge-jsonobjects.ps1',
    'scripts/test-remove-withdrawngrants.ps1',
    'scripts/test-setup-env-integration.ps1',
    'scripts/test-set-azdevopsdefaultorg.ps1',
    'scripts/test-new-workingtreepatch.ps1',
    'scripts/test-invoke-testsinwsl.ps1'
)

# Prints the message and stops with exit code $Code, so callers see a failure in $LASTEXITCODE
# whether this script was run with -File or from a session.
function Stop-Run {
    param([string] $Message, [int] $Code = 1)
    Write-Host "Invoke-TestsInWsl.ps1: $Message" -ForegroundColor Red
    exit $Code
}

if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    Stop-Run 'wsl.exe not found. Install WSL (wsl --install), or run bash scripts/run-all-tests.sh in Git Bash.'
}

$distroArgs = @()
if ($Distro) { $distroArgs = @('-d', $Distro) }

# Runs a command in WSL, its output going to the console. Returns the exit code.
function Invoke-InWsl {
    param([string[]] $Arguments)
    & wsl.exe @distroArgs @Arguments | Out-Host
    return $LASTEXITCODE
}

# Runs a command in WSL and returns its first line of output.
function Get-FromWsl {
    param([string[]] $Arguments)
    $out = & wsl.exe @distroArgs @Arguments
    if ($LASTEXITCODE -ne 0 -or -not $out) {
        Stop-Run "'wsl.exe $($Arguments -join ' ')' failed (exit $LASTEXITCODE). Is the distribution installed, and does it start?"
    }
    return ([string]@($out)[0]).Trim()
}

# Runs git in the checkout and returns its output, stopping when it fails.
function Get-FromGit {
    param([string[]] $Arguments)
    $out = & git -C $PSScriptRoot @Arguments
    if ($LASTEXITCODE -ne 0) { Stop-Run "'git $($Arguments -join ' ')' failed in $PSScriptRoot" }
    return ([string]@($out)[0]).Trim()
}

$repoRoot = Get-FromGit @('rev-parse', '--show-toplevel')
$repoRootWindows = $repoRoot -replace '/', '\'
# The commit the patch is made against and the clone is reset to: noted once, so a commit made
# meanwhile can't pull them apart.
$commit = Get-FromGit @('rev-parse', 'HEAD')
# WSL's git can't follow a linked worktree's .git file (it holds a Windows path), but it can read
# the common git directory, which holds every worktree's commits.
$commonDir = Get-FromGit @('rev-parse', '--path-format=absolute', '--git-common-dir')

$srcWsl = Get-FromWsl @('-e', 'wslpath', '-a', $repoRootWindows)
$commonDirWsl = Get-FromWsl @('-e', 'wslpath', '-a', ($commonDir -replace '/', '\'))
if (-not $CloneDir) {
    $wslHome = Get-FromWsl @('--cd', '~', '-e', 'pwd')
    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    $bytes = $sha1.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($repoRootWindows.ToLowerInvariant()))
    $hash = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 8)
    $CloneDir = "$wslHome/.cache/run-all-tests/$(($repoRoot -split '/')[-1])-$hash"
}
elseif (-not $CloneDir.StartsWith('/')) {
    Stop-Run "-CloneDir must be an absolute WSL path (starting with /), not '$CloneDir'" 2
}

$patch = [System.IO.Path]::GetTempFileName()
try {
    Write-Host "== Syncing $repoRootWindows ($($commit.Substring(0, 7)) and its working copy) into WSL at $CloneDir"
    New-WorkingTreePatch -RepoRoot $repoRoot -OutFile $patch -Base $commit
    $patchWsl = Get-FromWsl @('-e', 'wslpath', '-a', $patch)
    # Started at /, not in the checkout: in a linked worktree WSL's git can't follow the .git file
    # around it (it holds a Windows path) and stops at the first command. wsl-sync.sh leaves its
    # starting directory too; every path here is absolute.
    $code = Invoke-InWsl @('--cd', '/', '-e', 'bash', "$srcWsl/scripts/wsl-sync.sh", $commonDirWsl, $commit, $CloneDir, $patchWsl)
    if ($code -ne 0) { Stop-Run "the sync failed (exit $code); nothing was tested" }
}
finally {
    Remove-Item -LiteralPath $patch -Force -ErrorAction SilentlyContinue
}

$failed = $false
Write-Host '== Running scripts/run-all-tests.sh in WSL'
$code = Invoke-InWsl (@('--cd', $CloneDir, '-e', 'bash', 'scripts/run-all-tests.sh') + $Tests)
if ($code -eq 2) { Stop-Run 'run-all-tests.sh stopped before running any test (its reason is above); the Windows PowerShell 5.1 tests were not run' 2 }
if ($code -ne 0) { $failed = $true }

if ($SkipWindowsPowerShell -or $Tests.Count -gt 0) {
    Write-Host '== Skipping the Windows PowerShell 5.1 tests'
}
else {
    Write-Host '== Running the Windows PowerShell 5.1 tests on Windows'
    $logDir = Join-Path ([System.IO.Path]::GetTempPath()) ('test-inwsl-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $logDir | Out-Null
    $winFailed = @()
    foreach ($test in $WindowsPowerShellTests) {
        $name = [System.IO.Path]::GetFileNameWithoutExtension($test)
        $out = Join-Path $logDir "$name.out.log"
        $err = Join-Path $logDir "$name.err.log"
        $started = Get-Date
        $p = Start-Process -FilePath 'powershell.exe' -Wait -PassThru -NoNewWindow `
            -WorkingDirectory $repoRootWindows `
            -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$repoRootWindows\$($test -replace '/', '\')`"") `
            -RedirectStandardOutput $out -RedirectStandardError $err
        $secs = [int]((Get-Date) - $started).TotalSeconds
        if ($p.ExitCode -eq 0) {
            Write-Host "PASS  $name (5.1, ${secs}s)"
        }
        else {
            Write-Host "FAIL  $name (5.1, ${secs}s), last lines of $out and $($err):"
            Get-Content -LiteralPath $out, $err -Tail 25 | ForEach-Object { Write-Host "      $_" }
            $winFailed += $name
        }
    }
    if ($winFailed.Count -gt 0) {
        Write-Host "Windows PowerShell 5.1: $($winFailed.Count) failed: $($winFailed -join ', '); logs: $logDir"
        $failed = $true
    }
    else {
        Write-Host "Windows PowerShell 5.1: $($WindowsPowerShellTests.Count) passed"
        Remove-Item -LiteralPath $logDir -Recurse -Force
    }
}

if ($failed) { exit 1 }
exit 0
