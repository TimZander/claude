// How create-pr.mjs starts git, gh, az and bash scripts.
//
// On Linux and macOS that is simply by name. Windows needs more:
//   - it looks for a program in the current folder first, which is the repository, so a gh.exe
//     committed there would run. Only absolute folders on PATH are searched here;
//   - az is a shell script beside a .cmd file. Node can't start either, and cmd.exe would interpret
//     what is in a title, so the script runs in Git's own bash. A plain `bash` can be WSL's.
import { spawnSync } from 'node:child_process'
import { statSync } from 'node:fs'
import { isAbsolute, join } from 'node:path'

const MAX_BYTES = 64 * 1024 * 1024
const NOT_FOUND = 127
const IS_WINDOWS = process.platform === 'win32'

/** @param {string} path */
const isFile = path => statSync(path, { throwIfNoEntry: false })?.isFile() ?? false

/** Where Windows finds a program: its .exe, or a shell script of that name. @param {string} name */
function find(name) {
  const folders = (process.env.PATH ?? '').split(';').map(x => x.trim().replace(/^"(.*)"$/, '$1')).filter(x => isAbsolute(x))
  return folders.flatMap(x => [join(x, `${name}.exe`), join(x, name)]).find(isFile)
}

/** @type {string | undefined} */
let bash
function gitBash() {
  // <Git>/mingw64/libexec/git-core
  bash ??= join(call('git', ['--exec-path']).stdout.trim(), '..', '..', '..', 'bin', 'bash.exe')
  return bash
}

/** Separates arguments in the environment; no argument holds it. */
const SEPARATOR = '\x1f'

/**
 * Runs a program and waits for it. What isn't captured goes to this process's own output.
 * @param {string} name @param {string[]} args
 * @param {{ stdout?: 'pipe' | 'inherit' | 'ignore', stderr?: 'pipe' | 'inherit' | 'ignore' }} [output]
 * @returns {{ status: number, stdout: string, stderr: string }} status is 127 when there is no such program
 */
export function call(name, args, { stdout = 'pipe', stderr = 'inherit' } = {}) {
  const file = IS_WINDOWS ? find(name) : name
  if (file === undefined) {
    return { status: NOT_FOUND, stdout: '', stderr: `${name} not found` }
  }
  return IS_WINDOWS && !/\.exe$/i.test(file) ? callScript(file, args, { stdout, stderr }) : start(file, args, { stdout, stderr })
}

/** Runs a bash script. @type {(file: string, args: string[], output?: Parameters<typeof call>[2]) => ReturnType<typeof call>} */
export function callScript(file, args, { stdout = 'pipe', stderr = 'inherit' } = {}) {
  if (!IS_WINDOWS) {
    return start('bash', [file, ...args], { stdout, stderr })
  }
  // The arguments go through the environment, because Git's bash reads quotes, patterns and paths in
  // its command line in its own way. set -f and IFS make it split at the separator and nowhere else.
  const env = {
    ...process.env,
    CRAFT_PR_ARGS: [file.replaceAll('\\', '/'), ...args].join(SEPARATOR),
    CRAFT_PR_SEPARATOR: SEPARATOR,
    MSYS_NO_PATHCONV: '1',
    MSYS2_ARG_CONV_EXCL: '*',
  }
  return start(gitBash(), ['-c', 'set -f; IFS=$CRAFT_PR_SEPARATOR; exec bash $CRAFT_PR_ARGS'], { stdout, stderr }, { env })
}

/** @param {string} file @param {string[]} args @param {{ stdout: 'pipe' | 'inherit' | 'ignore', stderr: 'pipe' | 'inherit' | 'ignore' }} output @param {import('node:child_process').SpawnSyncOptions} [options] */
function start(file, args, { stdout, stderr }, options = {}) {
  const run = spawnSync(file, args, { ...options, stdio: ['inherit', stdout, stderr], encoding: 'utf8', maxBuffer: MAX_BYTES })
  const status = run.error ? (/** @type {NodeJS.ErrnoException} */ (run.error).code === 'ENOENT' ? NOT_FOUND : 1) : run.status ?? 1
  return { status, stdout: run.stdout?.toString() ?? '', stderr: run.error?.message ?? run.stderr?.toString() ?? '' }
}
