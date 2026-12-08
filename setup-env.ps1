<#
.SYNOPSIS
    Bootstraps the developer's local environment.

.DESCRIPTION
    1. Installs global git hooks via core.hooksPath
    2. Syncs team standards into ~/.claude/CLAUDE.md
    3. Merges team settings into ~/.claude/settings.json
    4. Sets the Azure DevOps CLI default organization, when none is set

    Safe to re-run — updates in place without duplication.

    SETUP_ENV_AZ, when set, names the az executable step 4 runs instead of
    `az`. It is for the tests (scripts/test-set-azdevopsdefaultorg.ps1); leave
    it unset.
#>

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
# Keep in step with TEAM_ADO_ORG in setup-env.sh.
$TeamAdoOrg = 'https://dev.azure.com/bgvone'

###############################################################################
# 1. Global git hooks
###############################################################################

$HooksDir = Join-Path $HOME '.git-hooks'
$HooksManifest = Join-Path (Join-Path $RepoRoot 'hooks') 'hooks.json'

Write-Host '=== Git Hooks ==='

if (-not (Test-Path $HooksManifest)) {
    Write-Warning "Hooks manifest not found: $HooksManifest"
}
else {
    if (-not (Test-Path $HooksDir)) {
        New-Item -ItemType Directory -Path $HooksDir -Force | Out-Null
    }

    $Manifest = Get-Content -Path $HooksManifest -Raw | ConvertFrom-Json

    foreach ($Hook in $Manifest.hooks) {
        # Skip disabled hooks (enabled defaults to true)
        if ($null -ne $Hook.enabled -and $Hook.enabled -eq $false) {
            continue
        }

        $SourcePath = Join-Path (Join-Path $RepoRoot 'hooks') $Hook.source
        $TargetPath = Join-Path $HooksDir $Hook.name

        if (-not (Test-Path $SourcePath)) {
            Write-Warning "Hook source not found: $SourcePath"
            continue
        }

        $SourceContent = Get-Content -Path $SourcePath -Raw
        $NeedsUpdate = $true
        $Action = 'Installed'

        if (Test-Path $TargetPath) {
            $TargetContent = Get-Content -Path $TargetPath -Raw
            if ($SourceContent -eq $TargetContent) {
                Write-Host "Hook '$($Hook.name)' is already up to date."
                $NeedsUpdate = $false
            }
            else {
                $Action = 'Updated'
            }
        }

        if ($NeedsUpdate) {
            Copy-Item -Path $SourcePath -Destination $TargetPath -Force
            Write-Host "$Action hook '$($Hook.name)'."
        }
    }

    # Set core.hooksPath globally (use forward slashes for git compatibility)
    $CurrentHooksPath = git config --global core.hooksPath 2>$null
    $HooksDirForGit = $HooksDir -replace '\\', '/'
    if ($CurrentHooksPath -eq $HooksDirForGit -or $CurrentHooksPath -eq $HooksDir) {
        Write-Host "Global core.hooksPath already set to $HooksDir"
    }
    else {
        git config --global core.hooksPath $HooksDirForGit
        Write-Host "Set global core.hooksPath to $HooksDir"
    }
}

Write-Host ''

###############################################################################
# 2. Team standards sync
###############################################################################

Write-Host '=== Team Standards ==='

$StandardsFile = Join-Path (Join-Path $RepoRoot 'standards') 'CLAUDE.md'
$ClaudeDir = Join-Path $HOME '.claude'
$TargetFile = Join-Path $ClaudeDir 'CLAUDE.md'
$StandardsFailed = $false

if (-not (Test-Path $ClaudeDir)) {
    New-Item -ItemType Directory -Path $ClaudeDir -Force | Out-Null
}

if (-not (Test-Path $StandardsFile)) {
    Write-Warning "Standards file not found: $StandardsFile"
}
else {
    # The splice lives in its own script so it can be tested in isolation
    # (scripts/test-sync-teamstandards.ps1). When it refuses (damaged
    # markers), the settings sync below is independent, so carry on and fail
    # at the end.
    . (Join-Path (Join-Path $RepoRoot 'scripts') 'Sync-TeamStandards.ps1')
    try {
        Sync-TeamStandards -TargetFile $TargetFile -StandardsFile $StandardsFile
    }
    catch {
        $StandardsFailed = $true
        Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'Team standards were not synced; continuing with the remaining steps.' -ForegroundColor Red
    }
}

Write-Host ''

###############################################################################
# 3. Team settings sync
###############################################################################

Write-Host '=== Team Settings ==='

# The merge and the removal of withdrawn grants live in their own script so
# they can be tested in isolation (scripts/test-setup-env-integration.ps1). An
# incomplete sync (an unreadable withdrawn list) is reported there; carry on
# and fail at the end.
$SettingsFailed = $false
try {
    . (Join-Path (Join-Path $RepoRoot 'scripts') 'Sync-TeamSettings.ps1')
    $SettingsComplete = Sync-TeamSettings `
        -SettingsSource (Join-Path (Join-Path $RepoRoot 'standards') 'settings.json') `
        -WithdrawnSource (Join-Path (Join-Path $RepoRoot 'standards') 'withdrawn-allow.json') `
        -SettingsTarget (Join-Path $ClaudeDir 'settings.json')
    if (-not $SettingsComplete) { $SettingsFailed = $true }
}
catch {
    $SettingsFailed = $true
    Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red
}
if ($SettingsFailed) {
    Write-Host 'Team settings were not fully synced; continuing with the remaining steps.' -ForegroundColor Red
}

Write-Host ''

###############################################################################
# 4. Azure DevOps CLI default organization
###############################################################################

Write-Host '=== Azure DevOps CLI ==='

# Never fails setup: missing tools and az errors are reported and skipped
# inside the function; anything else (a missing script, say) is caught here.
try {
    . (Join-Path (Join-Path $RepoRoot 'scripts') 'Set-AzDevOpsDefaultOrg.ps1')
    Set-AzDevOpsDefaultOrg -Organization $TeamAdoOrg
}
catch {
    Write-Warning "Could not set the Azure DevOps default organization: $($_.Exception.Message)"
}

Write-Host ''
if ($StandardsFailed -or $SettingsFailed) {
    Write-Host '=== Setup finished with errors: team standards or settings were not fully synced (see above) ===' -ForegroundColor Red
    exit 1
}
Write-Host '=== Setup complete ==='
