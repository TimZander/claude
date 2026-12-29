// bash.mjs findBash: which bash npm scripts run through. Git Bash next to git.exe, never WSL's,
// then Program Files; plain `bash` off Windows. Paths are written with / here and turned into
// Windows ones (w), so nothing needs escaping.
import assert from 'node:assert/strict'
import { join, posix } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { SCRIPTS } from './helpers.mjs'

const { findBash, isInside } = await import(pathToFileURL(join(SCRIPTS, 'bash.mjs')).href)

const BACKSLASH = String.fromCharCode(92)
/** @param {unknown} x */
const w = x => typeof x === 'string' ? x.split('/').join(BACKSLASH) : x
/** @param {Record<string, string>} env */
const we = x => Object.fromEntries(Object.entries(x).map(([k, v]) => [k, w(v)]))

const sys = 'C:/Windows/System32'
const env = { Path: `${sys};C:/Program Files/Git/cmd;C:/Users/u/AppData/Local/Microsoft/WindowsApps`, SystemRoot: 'C:/Windows', ProgramFiles: 'C:/Program Files' }
const wsl = [`${sys}/bash.exe`, 'C:/Users/u/AppData/Local/Microsoft/WindowsApps/bash.exe']

for (const [what, platform, given, files, want, repo = 'C:/repo'] of [
  ['linux', 'linux', {}, [], 'bash'],
  ['darwin', 'darwin', { PATH: '/usr/bin' }, [], 'bash'],
  ['SDD_BASH', 'win32', { ...env, SDD_BASH: 'D:/x/bash.exe' }, [], 'D:/x/bash.exe'],
  ['git in Git/cmd, WSL first on Path', 'win32', env, [...wsl, 'C:/Program Files/Git/cmd/git.exe', 'C:/Program Files/Git/bin/bash.exe'], 'C:/Program Files/Git/bin/bash.exe'],
  ['git in Git/mingw64/bin', 'win32', { ...env, Path: `${sys};D:/Git/mingw64/bin` }, [...wsl, 'D:/Git/mingw64/bin/git.exe', 'D:/Git/bin/bash.exe'], 'D:/Git/bin/bash.exe'],
  ['no git on Path', 'win32', { ...env, Path: sys }, [...wsl, 'C:/Program Files/Git/bin/bash.exe'], 'C:/Program Files/Git/bin/bash.exe'],
  ['a per-user install', 'win32', { ...env, Path: sys, LOCALAPPDATA: 'C:/Users/u/AppData/Local' }, [...wsl, 'C:/Users/u/AppData/Local/Programs/Git/bin/bash.exe'], 'C:/Users/u/AppData/Local/Programs/Git/bin/bash.exe'],
  ['another bash on Path', 'win32', { ...env, Path: `${sys};C:/msys64/usr/bin` }, [...wsl, 'C:/msys64/usr/bin/bash.exe'], 'C:/msys64/usr/bin/bash.exe'],
  ['only WSL', 'win32', env, wsl, null],
  ['windir, other case', 'win32', { PATH: 'c:/windows/system32', windir: 'C:/WINDOWS' }, ['c:/windows/system32/bash.exe'], null],
  ['SystemRoot with a trailing separator', 'win32', { ...env, SystemRoot: 'C:/Windows/' }, wsl, null],
  ['a relative Path entry is the repository, never searched', 'win32', { ...env, Path: `.;scripts;${sys}` }, [...wsl, 'bash.exe', 'scripts/bash.exe', 'git.exe', 'bin/bash.exe'], null],
  ['npm puts the repository on Path, never searched', 'win32', { ...env, Path: `C:/Repo/node_modules/.bin;${env.Path}` },
    [...wsl, 'C:/Repo/node_modules/.bin/git.exe', 'C:/Repo/node_modules/.bin/bash.exe', 'C:/Repo/node_modules/bin/bash.exe', 'C:/Repo/bin/bash.exe', 'C:/Program Files/Git/cmd/git.exe', 'C:/Program Files/Git/bin/bash.exe'],
    'C:/Program Files/Git/bin/bash.exe'],
  ['the repository on Path in another case', 'win32', { ...env, Path: `c:/repo/tools;C:/REPO;${sys}` }, [...wsl, 'c:/repo/tools/bash.exe', 'C:/REPO/bash.exe'], null],
  ['a folder beside the repository that shares its name', 'win32', { ...env, Path: `C:/repo-tools;${sys}` }, [...wsl, 'C:/repo-tools/bash.exe'], 'C:/repo-tools/bash.exe'],
  ['a folder above the repository', 'win32', { ...env, Path: `C:/;${sys}` }, [...wsl, 'C:/bash.exe'], 'C:/bash.exe'],
  ['a dotted folder in the repository', 'win32', { ...env, Path: `C:/repo/..tools;${sys}` }, [...wsl, 'C:/repo/..tools/bash.exe'], null],
  ['a quoted entry and one with dots, into the repository', 'win32', { ...env, Path: `"C:/repo/a";C:/other/../repo/b;${sys}` }, [...wsl, 'C:/repo/a/bash.exe', 'C:/repo/b/bash.exe', 'C:/other/../repo/b/bash.exe'], null],
  ['git beside a repository named bin', 'win32', { ...env, Path: `C:/x/cmd;${sys}` }, [...wsl, 'C:/x/cmd/git.exe', 'C:/x/bin/bash.exe'], null, 'C:/x/bin'],
  ['the repository through a link', 'win32', { ...env, Path: `L:/tools;${sys}` }, [...wsl, 'L:/tools/bash.exe'], null],
  ['a parent folder npm put on Path', 'win32', { ...env, Path: `C:/node_modules/.bin;C:/Main/Node_Modules/.bin/;${env.Path}` },
    [...wsl, 'C:/node_modules/.bin/bash.exe', 'C:/Main/Node_Modules/.bin/git.exe', 'C:/Main/Node_Modules/.bin/bash.exe', 'C:/Program Files/Git/cmd/git.exe', 'C:/Program Files/Git/bin/bash.exe'],
    'C:/Program Files/Git/bin/bash.exe'],
  ['SDD_BASH in the repository', 'win32', { ...env, SDD_BASH: 'C:/repo/bash.exe' }, [], 'C:/repo/bash.exe'],
  ['a relative ProgramFiles', 'win32', { ...env, Path: sys, ProgramFiles: 'Program Files' }, [...wsl, 'Program Files/Git/bin/bash.exe'], null],
]) {
  test(`findBash_${what}_${want === null ? 'findsNone' : 'choosesExpectedBash'}`, () => {
    // Arrange
    const set = files.map(x => w(x).toLowerCase())
    const options = { platform, repo: String(w(repo)), real: (/** @type {string} */ x) => x.replace(/^L:/, 'C:' + BACKSLASH + 'repo'), env: platform === 'win32' ? we(given) : given, exists: (/** @type {string} */ x) => set.includes(x.toLowerCase()) }

    // Act
    const got = findBash(options)

    // Assert
    assert.equal(got, w(want))
  })
}

for (const [what, file, parent, want] of [
  ['the folder itself', '/repo', '/repo', true],
  ['a file in it', '/repo/bin/az', '/repo', true],
  ['a name in it that starts with two dots', '/repo/..tools/az', '/repo', true],
  ['a folder beside it that shares its name', '/repo-tools/az', '/repo', false],
  ['the folder above', '/', '/repo', false],
  ['another case, which is another folder', '/Repo/az', '/repo', false],
]) {
  test(`isInside_PosixPaths_${what}`, () => {
    // Arrange
    const path = posix

    // Act
    const inside = isInside(file, parent, path)

    // Assert
    assert.equal(inside, want)
  })
}
