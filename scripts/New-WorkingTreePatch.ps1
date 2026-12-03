# New-WorkingTreePatch: writes a patch that turns a repository's HEAD into its working copy:
# staged, unstaged and untracked changes (not ignored files), as git would store them, so a
# Windows checkout's CRLF files come out LF. It stages into a copy of the index, so the
# repository's own index and working tree are never touched.
# Used by scripts/Test-InWsl.ps1; tested by scripts/test-new-workingtreepatch.ps1.

function New-WorkingTreePatch {
    param(
        [Parameter(Mandatory)] [string] $RepoRoot,
        [Parameter(Mandatory)] [string] $OutFile
    )

    # git -C resolves a relative --output against the repository, not this session's location.
    $OutFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)

    $null = git -C $RepoRoot rev-parse --verify -q HEAD
    if ($LASTEXITCODE -ne 0) {
        throw "New-WorkingTreePatch: $RepoRoot is not a git repository with a commit"
    }
    $index = git -C $RepoRoot rev-parse --path-format=absolute --git-path index
    if ($LASTEXITCODE -ne 0) {
        throw "New-WorkingTreePatch: could not find the index of $RepoRoot"
    }

    $tempIndex = [System.IO.Path]::GetTempFileName()
    $savedIndexFile = $env:GIT_INDEX_FILE
    try {
        if (Test-Path -LiteralPath $index) {
            Copy-Item -LiteralPath $index -Destination $tempIndex -Force
        }
        else {
            Remove-Item -LiteralPath $tempIndex -Force
        }
        $env:GIT_INDEX_FILE = $tempIndex
        # safecrlf off: the LF/CRLF notices are expected here and only noise.
        git -C $RepoRoot -c core.safecrlf=false add -A
        if ($LASTEXITCODE -ne 0) {
            throw "New-WorkingTreePatch: staging the working copy of $RepoRoot failed"
        }
        git -C $RepoRoot diff --cached --binary --no-color --no-ext-diff "--output=$OutFile" HEAD
        if ($LASTEXITCODE -ne 0) {
            throw "New-WorkingTreePatch: writing the patch to $OutFile failed"
        }
    }
    finally {
        $env:GIT_INDEX_FILE = $savedIndexFile
        Remove-Item -LiteralPath $tempIndex -Force -ErrorAction SilentlyContinue
    }
}
