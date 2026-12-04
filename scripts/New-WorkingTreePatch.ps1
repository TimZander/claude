# New-WorkingTreePatch: writes a patch that turns a commit (default HEAD) into the repository's
# working copy: staged, unstaged and untracked changes (not ignored files), as git would store
# them. So text files are normalised the way a commit would normalise them: with
# core.autocrlf=true or an eol attribute, a Windows checkout's CRLF files come out LF.
# It stages into a copy of the index, so the repository's own index and working tree are never
# touched; staging does write the changed files' blobs into its object store, as loose objects
# that git gc later prunes.
# The patch uses fixed a/ and b/ prefixes and no textconv, whatever the user's diff config, so
# `git apply` reads it.
# Used by scripts/Invoke-TestsInWsl.ps1; tested by scripts/test-new-workingtreepatch.ps1.

function New-WorkingTreePatch {
    param(
        [Parameter(Mandatory)] [string] $RepoRoot,
        [Parameter(Mandatory)] [string] $OutFile,
        [string] $Base = 'HEAD'
    )

    # git -C resolves a relative --output against the repository, not this session's location.
    $OutFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)

    $null = git -C $RepoRoot rev-parse --verify -q "$Base^{commit}"
    if ($LASTEXITCODE -ne 0) {
        throw "New-WorkingTreePatch: $RepoRoot is not a git repository with the commit '$Base'"
    }
    $index = git -C $RepoRoot rev-parse --path-format=absolute --git-path index
    if ($LASTEXITCODE -ne 0) {
        throw "New-WorkingTreePatch: could not find the index of $RepoRoot (git 2.31 or later is needed)"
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
        git -C $RepoRoot diff --cached --binary --no-color --no-ext-diff --no-textconv --no-relative `
            --src-prefix=a/ --dst-prefix=b/ "--output=$OutFile" $Base --
        if ($LASTEXITCODE -ne 0) {
            throw "New-WorkingTreePatch: writing the patch to $OutFile failed"
        }
    }
    finally {
        $env:GIT_INDEX_FILE = $savedIndexFile
        Remove-Item -LiteralPath $tempIndex -Force -ErrorAction SilentlyContinue
    }
}
