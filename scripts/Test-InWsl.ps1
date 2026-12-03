<#
.SYNOPSIS
    Runs this repository's tests inside WSL, then the Windows PowerShell 5.1 tests on Windows.

.DESCRIPTION
    On Windows, Git Bash starts every process slowly, and endpoint security adds to it, so the
    bash test suites take many times longer than in CI. This runs them in WSL instead:

    1. Writes a patch of your working copy (staged, unstaged and untracked changes; not ignored
       files) with New-WorkingTreePatch. Your index and files are not touched.
    2. In WSL, brings a clone on WSL's own filesystem up to your HEAD plus that patch
       (scripts/wsl-sync.sh). The clone is LF, as CI sees the repository, whatever
       core.autocrlf your checkout uses.
    3. In the clone, runs scripts/run-all-tests.sh: every test in scripts/all-tests.txt, with
       git isolated from your global config and hooks.
    4. Back on Windows, runs the tests CI runs under Windows PowerShell 5.1, which WSL cannot
       run, from your checkout.

    Needs WSL with git, bash and python3. Tests needing node, node 22, pwsh, Pillow or python3-venv
    are skipped, and named, when WSL lacks them. The tests CI runs under Git Bash on Windows
    (start-work, sdd's npm-scripts area) are not repeated under Git Bash here; CI covers them.

.PARAMETER Tests
    Names from scripts/all-tests.txt to run instead of all of them. Giving names skips step 4.

.PARAMETER Distro
    The WSL distribution. Default: WSL's default distribution.

.PARAMETER CloneDir
    The clone's path inside WSL. Default: ~/.cache/run-all-tests/<this checkout's folder name>.
    It must not be a directory wsl-sync.sh did not create: everything in it is discarded each run.

.PARAMETER SkipWindowsPowerShell
    Skips step 4.

.EXAMPLE
    .\scripts\Test-InWsl.ps1

.EXAMPLE
    .\scripts\Test-InWsl.ps1 -Tests sdd-smoke, ci-smoke
#>
[CmdletBinding()]
param(
    [string[]] $Tests = @(),
    [string] $Distro,
    [string] $CloneDir,
    [switch] $SkipWindowsPowerShell
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'New-WorkingTreePatch.ps1')

# The tests the workflows run with `shell: powershell` (Windows PowerShell 5.1).
# scripts/test_run-all-tests.sh fails when this list falls behind .github/workflows/.
$WindowsPowerShellTests = @(
    'scripts/test-sync-teamstandards.ps1',
    'scripts/test-merge-jsonobjects.ps1',
    'scripts/test-remove-withdrawngrants.ps1',
    'scripts/test-setup-env-integration.ps1',
    'scripts/test-set-azdevopsdefaultorg.ps1',
    'scripts/test-new-workingtreepatch.ps1'
)

if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    Write-Error 'Test-InWsl.ps1: wsl.exe not found. Install WSL (wsl --install), or run bash scripts/run-all-tests.sh in Git Bash.'
}

$distroArgs = @()
if ($Distro) { $distroArgs = @('-d', $Distro) }

# Runs a command in WSL, its output going straight to the console. Returns the exit code.
function Invoke-InWsl {
    param([string[]] $Arguments)
    & wsl.exe @distroArgs @Arguments | Out-Host
    return $LASTEXITCODE
}

# Runs a command in WSL and returns its single line of output.
function Get-FromWsl {
    param([string[]] $Arguments)
    $out = & wsl.exe @distroArgs @Arguments
    if ($LASTEXITCODE -ne 0 -or -not $out) {
        Write-Error "Test-InWsl.ps1: 'wsl.exe $($Arguments -join ' ')' failed (exit $LASTEXITCODE). Is the distribution installed and does it start?"
    }
    return ([string]@($out)[0]).Trim()
}

$repoRoot = (git -C $PSScriptRoot rev-parse --show-toplevel)
if ($LASTEXITCODE -ne 0) { Write-Error 'Test-InWsl.ps1: not inside a git checkout' }
$repoRootWindows = $repoRoot -replace '/', '\'

$srcWsl = Get-FromWsl @('-e', 'wslpath', '-a', $repoRootWindows)
if (-not $CloneDir) {
    $wslHome = Get-FromWsl @('--cd', '~', '-e', 'pwd')
    $CloneDir = "$wslHome/.cache/run-all-tests/$(Split-Path -Leaf $repoRootWindows)"
}

$patch = [System.IO.Path]::GetTempFileName()
$failed = $false
try {
    Write-Host "== Syncing $repoRootWindows into WSL at $CloneDir"
    New-WorkingTreePatch -RepoRoot $repoRoot -OutFile $patch
    $patchWsl = Get-FromWsl @('-e', 'wslpath', '-a', $patch)
    $code = Invoke-InWsl @('-e', 'bash', "$srcWsl/scripts/wsl-sync.sh", $srcWsl, $CloneDir, $patchWsl)
    if ($code -ne 0) { Write-Error "Test-InWsl.ps1: the sync failed (exit $code); nothing was tested" }
}
finally {
    Remove-Item -LiteralPath $patch -Force -ErrorAction SilentlyContinue
}

Write-Host "== Running scripts/run-all-tests.sh in WSL"
$code = Invoke-InWsl (@('--cd', $CloneDir, '-e', 'bash', 'scripts/run-all-tests.sh') + $Tests)
if ($code -eq 2) { exit 2 }
if ($code -ne 0) { $failed = $true }

if ($SkipWindowsPowerShell -or $Tests.Count -gt 0) {
    Write-Host "== Skipping the Windows PowerShell 5.1 tests"
}
else {
    Write-Host "== Running the Windows PowerShell 5.1 tests on Windows"
    $logDir = Join-Path ([System.IO.Path]::GetTempPath()) ("test-inwsl-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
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
