// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// Runs one of the sdd bash scripts for an npm script, on every platform:
//
//   node scripts/sdd/bash.mjs <script> [<args>...]
//
// npm runs package.json scripts through cmd.exe on Windows, where a bare `bash` is either
// missing or WSL's (C:\Windows\System32\bash.exe, or the WindowsApps launcher), which runs the
// script inside Linux, against another node and git. So on Windows this finds Git Bash: next to
// the git.exe on PATH, then under Program Files and the per-user install, then any other
// bash.exe on PATH that isn't WSL's; never one in the repository or in a node_modules/.bin.
// Elsewhere it runs `bash` from PATH, as `bash <script>` did.
// SDD_BASH, when set, names the bash to run, on any platform.
//
// The arguments reach bash as they are, never through a shell.
//
// Exit status: the script's own; 2 a usage error; 127 when no bash is found.
import { spawnSync } from 'node:child_process'
import { existsSync, realpathSync } from 'node:fs'
import { dirname, win32 } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

/** @param {Record<string, string | undefined>} env @param {string} name Windows names are case-insensitive. */
function envGet(env, name) {
  const key = Object.keys(env).find(x => x.toLowerCase() === name.toLowerCase())
  return key === undefined ? undefined : env[key]
}

/**
 * Is this bash.exe WSL's? Under the Windows directory (System32\bash.exe), or the Store
 * launcher under WindowsApps.
 * @param {string} file
 * @param {Record<string, string | undefined>} env
 */
function isWsl(file, env) {
  const path = win32.normalize(file).toLowerCase()
  // Without its trailing separators, so a SystemRoot set to C:\Windows\ still matches.
  const windows = win32.normalize(envGet(env, 'SystemRoot') ?? envGet(env, 'windir') ?? 'C:\\Windows').toLowerCase().replace(/\\+$/, '')
  return path.startsWith(`${windows}\\`) || path.includes('\\windowsapps\\')
}

/**
 * Is the file or folder this folder, or inside it? Windows paths, in any case, unless `path` is
 * node's posix.
 * @param {string} file
 * @param {string} parent
 * @param {import('node:path').PlatformPath} [path]
 */
export function isInside(file, parent, path = win32) {
  const rest = path.relative(parent, file)
  return rest !== '..' && !rest.startsWith(`..${path.sep}`) && !path.isAbsolute(rest)
}

/**
 * The bash to run, or null when there is none.
 * @param {{ platform: string, env: Record<string, string | undefined>, exists: (file: string) => boolean, repo: string, real: (file: string) => string }} options
 *   repo: the repository's folder, its real path; real: a file's real path (links, 8.3 names)
 * @returns {string | null}
 */
export function findBash({ platform, env, exists, repo, real }) {
  const chosen = envGet(env, 'SDD_BASH')
  if (chosen !== undefined && chosen !== '') {
    return chosen
  }
  if (platform !== 'win32') {
    return 'bash'
  }
  // Absolute entries only: a relative one (`.`) resolves against the repository npm runs in, so
  // a bash.exe or git.exe committed there would be chosen. And none of the node_modules\.bin
  // that npm puts first, for this folder and every one above it (a worktree's main checkout).
  const dirs = (envGet(env, 'PATH') ?? '').split(';').map(x => x.trim().replace(/^"(.*)"$/, '$1'))
    .filter(x => win32.isAbsolute(x) && !/\\node_modules\\\.bin\\?$/i.test(win32.normalize(x)))
  const candidates = []
  // Git for Windows puts git.exe in Git\cmd (the default), Git\bin or Git\mingw64\bin; its
  // bash is Git\bin\bash.exe, which sets up PATH for the tools the scripts use.
  for (const dir of dirs) {
    if (exists(win32.join(dir, 'git.exe'))) {
      candidates.push(win32.join(dir, '..', 'bin', 'bash.exe'), win32.join(dir, 'bash.exe'), win32.join(dir, '..', '..', 'bin', 'bash.exe'))
    }
  }
  for (const root of [envGet(env, 'ProgramFiles'), envGet(env, 'ProgramW6432'), envGet(env, 'ProgramFiles(x86)')]) {
    if (root !== undefined && win32.isAbsolute(root)) {
      candidates.push(win32.join(root, 'Git', 'bin', 'bash.exe'))
    }
  }
  const local = envGet(env, 'LOCALAPPDATA')
  if (local !== undefined && win32.isAbsolute(local)) {
    candidates.push(win32.join(local, 'Programs', 'Git', 'bin', 'bash.exe'))
  }
  for (const dir of dirs) {
    candidates.push(win32.join(dir, 'bash.exe'))
  }
  // Whatever led to it, never a file in the repository itself.
  return candidates.find(x => !isWsl(x, env) && exists(x) && !isInside(x, repo) && !isInside(real(x), repo)) ?? null
}

/** A file's real path (links and 8.3 names resolved), or the path itself when it can't be read. @param {string} file */
export function realPath(file) {
  try {
    return realpathSync.native(file)
  } catch {
    return file
  }
}

function isMain() {
  try {
    return process.argv[1] !== undefined && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
  } catch {
    return false
  }
}

if (isMain()) {
  const [script, ...args] = process.argv.slice(2)
  if (script === undefined || script === '') {
    console.error('usage: bash.mjs <script> [<args>...]')
    process.exit(2)
  }
  const repo = realPath(dirname(dirname(dirname(fileURLToPath(import.meta.url)))))
  const bash = findBash({ platform: process.platform, env: process.env, exists: existsSync, repo, real: realPath })
  if (bash === null) {
    console.error('sdd: no bash found for npm scripts on Windows (WSL\'s doesn\'t count, nor one in this repository or a node_modules/.bin): install Git for Windows, or set SDD_BASH to a bash.exe')
    process.exit(127)
  }
  const result = spawnSync(bash, [script, ...args], { stdio: 'inherit' })
  if (result.error !== undefined) {
    console.error(`sdd: cannot run ${bash}: ${result.error.message}`)
    process.exit(127)
  }
  if (result.signal !== null) {
    process.kill(process.pid, result.signal)
  }
  process.exit(result.status ?? 1)
}
