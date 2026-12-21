// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// Do the specs validate now, do they still validate once every active change is archived, and
// does every active change hold complete base pins?
//
//   node check-specs.mjs [-C <dir>] [--rev <rev> | --worktree] [--no-archive]
//
// `bash check-specs.sh` with the same arguments starts this file, for CI and older callers. It
// is Node because Git Bash on Windows starts processes slowly.
//
// `openspec validate --strict` checks a change's deltas, not the main specs they produce, so a
// change can validate and still archive into a spec that does not (a MODIFIED requirement, for
// example, is checked against the length and Purpose rules only once it is in the main spec).
// This script runs all three checks in a temporary checkout of <rev> (default HEAD).
//
// --worktree    checks the working tree instead, uncommitted and untracked files included
//               (ignored ones aren't), without touching the index or any branch. For local use;
//               CI checks a commit.
// --no-archive  runs only `spec-validate`, for checks where an active change that no longer
//               archives mustn't fail, such as a deploy from the default branch. A PR's checks
//               never use it.
//
// <rev> is read as data. The OpenSpec CLI always comes from <dir>'s own node_modules, never from
// the checkout of <rev>, and a <rev> that tracks node_modules/ fails outright. CI relies on this
// to check a PR without running its code. A <rev> with symbolic links or submodules under
// openspec/ fails too, before the CLI runs: `openspec archive` writes through a linked capability
// folder, outside the checkout. So does one with another spelling of openspec/, such as OpenSpec/
// (a disk that ignores case checks it out into openspec/), or of a name in it that OpenSpec reads,
// such as openspec/Specs/, or with a malformed folder, or a control character in a name in openspec/.
//
// Prints `spec-validate: <state>`, `archived-specs: <state>` and `base-pins: <state>`, then as
// its last line `spec-checks: success|failure`. Pins are checked only when they are on
// (package.json "sdd": { "pins": ... }, default true); hashes are compared when the change is
// archived, not here. The CLI's own output is quoted (each line starts with `  | `), so text
// from <rev> never starts a line.
//
// Exit status: 0 success, 1 failure, 2 usage error, 3 internal error, 128+n when signal n
// stopped it (the temporary checkout is removed first, and no verdict is printed). When node
// itself can't start this file (a broken NODE_OPTIONS, a damaged install), the status is node's
// and there is no verdict either: a caller must read a missing verdict as a failure.
import { spawn } from 'node:child_process'
import { closeSync, copyFileSync, existsSync, lstatSync, openSync, readFileSync, realpathSync, rmSync, statSync, utimesSync, writeFileSync } from 'node:fs'
import { constants } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { AT_TOP, CHECK_OUT, cleanEnv, LIST_FILTERS, neutralise, NO_HOOKS, NOT_AT_TOP, run as sddArchive, scratchFolder, WHOLE_CHECKOUT, withoutFilters } from './sdd-archive.mjs'
import { commitFlaws, listOpenspec, listTop, tracksNodeModules } from './sdd-config.mjs'

/**
 * @typedef {{ dir: string, rev: string, worktree: boolean, archive: boolean }} Options
 * @typedef {{ ok: boolean, status: number | null, out: string, err: string }} Result status is null after a signal; out and err are bytes, one character each (latin1)
 * @typedef {{ cwd?: string, env?: Record<string, string>, stdio: import('node:child_process').StdioOptions }} RunOptions
 * @typedef {(...args: string[]) => Promise<Result>} Cli
 */

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const CLI = ['node_modules', '@fission-ai', 'openspec', 'bin', 'openspec.js']
const USAGE = 'usage: check-specs.mjs [-C <dir>] [--rev <rev> | --worktree] [--no-archive]'
const NOT_INSTALLED = 'OpenSpec is not installed. Installing is a person\'s decision (.claude/sdd-workflow.md), once they have read the branch\'s package.json, package-lock.json, scripts/sdd/ and any .npmrc: `npm ci --ignore-scripts --include=dev`'
const IDENTITY = { GIT_AUTHOR_NAME: 'sdd', GIT_AUTHOR_EMAIL: 'sdd@localhost', GIT_COMMITTER_NAME: 'sdd', GIT_COMMITTER_EMAIL: 'sdd@localhost' }
const MS_PER_SECOND = 1000
const RM_RETRIES = 5
const MAX_REASON_LINES = 3
// What a write fails with when its reader went away.
const READER_GONE = ['EPIPE', 'EOF']

class UsageError extends Error {}
/** A signal stopped the check. */
class Stopped extends Error {}
/** The check can't run here: exit 3, with the message as the reason, then what git said. */
class InternalError extends Error {
  /** @param {string} reason @param {string} [said] bytes */
  constructor(reason, said = '') {
    super(reason)
    this.said = said
  }
}

/** The first signal that arrived, or 0. */
let signalled = 0
/** Set while the temporary checkout is removed, which the first signal doesn't stop. */
let cleaning = false
/** @type {import('node:child_process').ChildProcess | null} the Node child running now */
let nodeChild = null

// --- output ----------------------------------------------------------------------------------

// Text from git and the CLI is handled as bytes, so what isn't UTF-8 comes out unchanged.
/** @param {string} line bytes */
const say = line => { process.stdout.write(Buffer.from(`${line}\n`, 'latin1')) }
/** @param {string} s */
const bytes = s => Buffer.from(s, 'utf8').toString('latin1')
/** @param {string} s */
const text = s => Buffer.from(s, 'latin1').toString('utf8')
/** @param {string} name @param {boolean} ok */
const verdict = (name, ok) => say(`${name}: ${ok ? 'success' : 'failure'}`)

/** Output as lines, blank ones included. @param {string} output */
export function linesOf(output) {
  return output === '' ? [] : output.replace(/\r?\n$/, '').split(/\r?\n/)
}

/**
 * Command output for the log: every line indented, with workflow-command syntax, carriage
 * returns and tabs broken, so text from the checked revision never starts a line.
 * @param {string} output
 */
export function quoted(output) {
  return linesOf(output).map(x => `  | ${neutralise(x).replace(/\t/g, ' ')}`)
}

/** @param {string} output */
const quote = output => quoted(output).forEach(x => say(x))

/**
 * What to print for the pin check, and whether it passed. Its verdict line comes from
 * sdd-specs.mjs, and its other lines start with `- `. A check that says it passed without a
 * verdict never ran, so it is a failure.
 * @param {{ ok: boolean, out: string }} pins
 * @returns {{ ok: boolean, lines: string[] }}
 */
export function pinReport({ ok, out }) {
  const all = linesOf(out)
  const lines = all.filter(x => /^(- |base-pins: )/.test(x))
  const judged = lines.some(x => x.startsWith('base-pins: '))
  const errors = all.filter(x => x.startsWith('sdd-specs: ')).map(x => neutralise(x.replace('sdd-specs: ', '- ')))
  if (ok && judged) {
    return { ok, lines }
  }
  const reason = errors.length > 0 || lines.length > 0 ? [] : ['- the pin check ended without a verdict']
  return { ok: false, lines: [...reason, ...lines, ...(judged ? [] : ['base-pins: failure']), ...errors] }
}

// --- child processes -------------------------------------------------------------------------

function stopIfSignalled() {
  if (signalled !== 0 && !cleaning) {
    throw new Stopped()
  }
}

/**
 * Runs a program to its end. A signal sent to this process stops a Node child at once, but lets
 * git finish, so no half-made checkout stays registered. (Ctrl+C in a terminal also reaches git
 * itself, which then cleans up after itself.)
 * @param {string} command
 * @param {string[]} args
 * @param {RunOptions} options
 * @returns {Promise<Result>}
 */
async function run(command, args, { cwd, env = {}, stdio }) {
  stopIfSignalled()
  /** @type {Result} */
  const result = await new Promise((done, reject) => {
    let out = ''
    let err = ''
    const child = spawn(command, args, { cwd, env: { ...cleanEnv(), ...env }, stdio })
    nodeChild = command === process.execPath ? child : null
    child.stdout?.setEncoding('latin1').on('data', x => { out += x })
    child.stderr?.setEncoding('latin1').on('data', x => { err += x })
    child.on('error', error => reject(new InternalError(`cannot run ${command}: ${error.message}`)))
    child.on('close', (code, signal) => {
      done({ ok: code === 0, status: code, out, err: signal === null ? err : `${err}stopped by ${signal}\n` })
    })
  }).finally(() => { nodeChild = null })
  stopIfSignalled()
  return result
}

/**
 * git's standard output (bytes) without its line end.
 * @param {string | undefined} cwd
 * @param {string} reason what it means when git fails
 * @param {string[]} args
 * @param {Record<string, string>} [env]
 * @param {number | 'ignore'} [stdin] an open file to read
 * @returns {Promise<string>}
 */
async function git(cwd, reason, args, env, stdin = 'ignore') {
  const ran = await run('git', args, { cwd, env, stdio: [stdin, 'pipe', 'pipe'] })
  if (!ran.ok) {
    throw new InternalError(reason, ran.err)
  }
  return ran.out.replace(/\r?\n$/, '')
}

/**
 * Runs a Node script with both its streams in one file, so their lines keep the order they were
 * written in.
 * @param {string} log
 * @param {string[]} args
 * @param {{ cwd?: string, env?: Record<string, string> }} [options]
 * @returns {Promise<Result>}
 */
async function logged(log, args, options = {}) {
  const fd = openSync(log, 'w')
  try {
    const { ok, status, err } = await run(process.execPath, args, { ...options, stdio: ['ignore', fd, fd] })
    return { ok, status, out: readFileSync(log, 'latin1') + err, err }
  } finally {
    closeSync(fd)
  }
}

// --- the checks ------------------------------------------------------------------------------

/**
 * @param {string[]} argv
 * @returns {Options}
 */
export function parse(argv) {
  const opts = { dir: '.', rev: '', worktree: false, archive: true }
  for (let i = 0; i < argv.length; i++) {
    const hasValue = i + 1 < argv.length
    if (argv[i] === '-C' && hasValue) {
      opts.dir = argv[++i]
    } else if (argv[i] === '--rev' && hasValue) {
      opts.rev = argv[++i]
    } else if (argv[i] === '--worktree') {
      opts.worktree = true
    } else if (argv[i] === '--no-archive') {
      opts.archive = false
    } else {
      throw new UsageError()
    }
  }
  if (opts.worktree && opts.rev !== '') {
    throw new UsageError()
  }
  return opts
}

/**
 * The working tree as a commit object: a throwaway index seeded from the real one, so the real
 * index, HEAD and branches are never touched. Only its files are read, so it has no parent.
 * @param {string} root
 * @param {string} scratch
 * @returns {Promise<string>}
 */
async function worktreeCommit(root, scratch) {
  const unreadable = 'cannot read the working tree'
  // The index a git hook names, when one runs this.
  const hook = process.env.GIT_INDEX_FILE
  const named = await git(root, unreadable, ['rev-parse', '--git-path', 'index'], hook ? { GIT_INDEX_FILE: hook } : {})
  // Relative in the main worktree; absolute in a linked one.
  const real = resolve(root, text(named))
  const index = join(scratch, 'index')
  const env = { GIT_INDEX_FILE: index }
  // The user's filters and sparse checkout stay: the files are read as a commit would read them.
  const as = [...NO_HOOKS, '-c', 'core.ignoreStat=false', '-c', 'core.fsmonitor=false']
  if (existsSync(real)) {
    copyFileSync(real, index)
    // Git looks into a file that changed no earlier than its index was written: it may have been
    // edited since, in the same second. Rounded down, so never later than the real one.
    const written = Math.floor(statSync(real).mtimeMs / MS_PER_SECOND)
    utimesSync(index, written, written)
    // The copy also has the user's marks for files to take as unchanged (core.ignoreStat sets them
    // too), and `add` would skip those. `ls-files -v` shows a marked file's letter in lower case. An
    // S is a file that a sparse checkout leaves out: that mark goes only if the file is there.
    const tagged = (await git(root, unreadable, [...as, 'ls-files', '-v', '-z'], env)).split('\0')
    const onDisk = (/** @type {string} */ x) => lstatSync(Buffer.from(`${bytes(root)}/${x}`, 'latin1'), { throwIfNoEntry: false }) !== undefined
    const marks = {
      '--no-assume-unchanged': tagged.filter(x => /^[a-z] /.test(x)).map(x => x.slice(2)),
      '--no-skip-worktree': tagged.filter(x => /^s /i.test(x)).map(x => x.slice(2)).filter(onDisk),
    }
    for (const [option, paths] of Object.entries(marks).filter(([, x]) => x.length > 0)) {
      const list = join(scratch, 'marked')
      writeFileSync(list, paths.map(x => `${x}\0`).join(''), 'latin1')
      const fd = openSync(list, 'r')
      try {
        await git(root, unreadable, [...as, 'update-index', option, '-z', '--stdin'], env, fd)
      } finally {
        closeSync(fd)
      }
    }
  }
  await git(root, unreadable, [...as, 'add', '-A', '.'], env)
  const tree = await git(root, unreadable, [...as, 'write-tree'], env)
  return git(root, unreadable, ['commit-tree', '-m', 'sdd: working tree', tree], IDENTITY)
}

/**
 * Archives every active change in the checkout, then validates the specs that gives.
 * @param {string} checkout
 * @param {Cli} cli
 * @returns {Promise<boolean>}
 */
async function checkArchived(checkout, cli) {
  /** @type {string[]} */
  const changes = []
  /** @type {string[]} */
  const errors = []
  const status = await sddArchive(['active', '-C', checkout], { out: x => { changes.push(x) }, err: x => { errors.push(x) }, signal: () => signalled })
  stopIfSignalled()
  if (status !== 0) {
    errors.forEach(quote)
    verdict('archived-specs', false)
    return false
  }
  if (changes.length === 0) {
    say('archived-specs: no-active-change')
    return true
  }
  for (const name of changes) {
    const archived = await cli('archive', name, '--yes')
    if (!archived.ok) {
      say(`- \`openspec archive ${name}\` failed:`)
      quote(archived.out)
      verdict('archived-specs', false)
      return false
    }
  }
  const specs = await cli('validate', '--specs', '--strict', '--no-interactive')
  quote(specs.out)
  verdict('archived-specs', specs.ok)
  return specs.ok
}

/**
 * Removes the temporary checkout. Never a reason to change the verdict: what can't be removed
 * (a file a virus scanner holds open) stays in the temporary folder.
 * @param {string} root
 * @param {string} checkout
 */
async function removeCheckout(root, checkout) {
  cleaning = true
  const unregister = () => git(root, 'cannot remove the checkout', ['worktree', 'remove', '--force', checkout]).then(() => true, () => false)
  if (!await unregister()) {
    removeFolder(checkout)
    // Only this checkout's registration, if it got that far: never `worktree prune`, which drops
    // every stale one in the repository.
    await unregister()
  }
}

/** @param {string} folder */
function removeFolder(folder) {
  try {
    rmSync(folder, { recursive: true, force: true, maxRetries: RM_RETRIES })
  } catch {
    // See removeCheckout.
  }
}

/**
 * @param {Options} opts
 * @param {string} scratch
 * @returns {Promise<boolean>} whether every check passed
 */
async function check(opts, scratch) {
  const root = text(await git(undefined, `${opts.dir} is not a git repository`, ['-C', opts.dir, 'rev-parse', '--show-toplevel']))
  const rev = opts.worktree ? 'the working tree' : opts.rev || 'HEAD'
  const commit = opts.worktree
    ? await worktreeCommit(root, scratch)
    : await git(root, `${rev} is not a commit`, ['rev-parse', '--verify', '--quiet', '--end-of-options', `${rev}^{commit}`])
  const cliFile = join(root, ...CLI)
  if (!existsSync(cliFile)) {
    throw new InternalError(NOT_INSTALLED)
  }
  const unlisted = `cannot list the files of ${rev}`
  const refusals = []
  const top = await git(root, unlisted, listTop(commit))
  if (tracksNodeModules(top)) {
    refusals.push(`- ${oneLine(rev)} tracks node_modules/: refusing to check it`)
  }
  const flaws = commitFlaws(top, await git(root, unlisted, listOpenspec(commit)))
  if (flaws.length > 0) {
    refusals.push(`- ${oneLine(rev)} has what openspec/ can't have: refusing to check it`)
    // One at a time: very many would be too many arguments for one push.
    flaws.forEach(x => { refusals.push(`- ${x.what}: ${oneLine(text(x.name))}`) })
  }
  if (refusals.length > 0) {
    refusals.forEach(x => say(x))
    for (const name of ['spec-validate', 'archived-specs', 'base-pins']) {
      verdict(name, false)
    }
    return false
  }

  const checkout = join(scratch, 'rev')
  const log = join(scratch, 'out')
  /** @type {Cli} */
  const cli = (...args) => logged(log, [cliFile, ...args], { cwd: checkout, env: { OPENSPEC_TELEMETRY: '0' } })
  try {
    const asCommitted = [...NO_HOOKS, ...WHOLE_CHECKOUT]
    await git(root, `cannot check out ${rev}`, [...asCommitted, 'worktree', 'add', '-q', '--no-checkout', '--detach', '--end-of-options', checkout, commit])
    if ((await git(checkout, NOT_AT_TOP, AT_TOP)).trim() !== 'true') {
      throw new InternalError(NOT_AT_TOP)
    }
    const filters = await run('git', LIST_FILTERS, { cwd: checkout, stdio: ['ignore', 'pipe', 'pipe'] })
    // 1: there are none.
    if (filters.status !== 0 && filters.status !== 1) {
      throw new InternalError('cannot list the git filters of this repository', filters.err)
    }
    await git(checkout, `cannot check out ${rev}`, [...asCommitted, ...withoutFilters(filters.out), ...CHECK_OUT])
    const now = await cli('validate', '--all', '--strict', '--no-interactive')
    quote(now.out)
    verdict('spec-validate', now.ok)
    if (!opts.archive) {
      say('archived-specs: skipped')
      say('base-pins: skipped')
      return now.ok
    }
    // Every check runs, whatever the ones before it said.
    const archived = await checkArchived(checkout, cli)
    // Pins, read from the commit with this checkout's parsers.
    const pins = pinReport(await logged(log, [join(SCRIPT_DIR, 'sdd-specs.mjs'), 'check', '-C', root, '--cli-root', root, '--rev', commit]))
    pins.lines.forEach(x => say(x))
    return now.ok && archived && pins.ok
  } finally {
    await removeCheckout(root, checkout)
  }
}

// --- the command line ------------------------------------------------------------------------

/** Text for the middle of one log line, as bytes. @param {string} s */
export function oneLine(s) {
  return neutralise(bytes(s.replace(/[\r\n\t]+/g, ' ')))
}

/**
 * @param {string[]} argv
 * @returns {Promise<number>} the exit status
 */
async function main(argv) {
  if (process.platform === 'win32') {
    // Without it, git.exe is looked for in the current folder before PATH.
    process.env.NoDefaultCurrentDirectoryInExePath = '1'
  }
  for (const signal of /** @type {const} */ (['SIGINT', 'SIGTERM', 'SIGHUP'])) {
    process.on(signal, () => {
      signalled ||= constants.signals[signal]
      nodeChild?.kill(signal)
    })
  }
  // Output that was lost (to a full disk, say) is never a success. A reader that went away is no
  // failure: it didn't want the rest.
  let lost = false
  process.stdout.on('error', error => { lost ||= !READER_GONE.includes(/** @type {NodeJS.ErrnoException} */ (error).code ?? '') })
  process.on('exit', code => {
    if (lost && code === 0) {
      process.exitCode = 3
    }
  })
  let scratch = ''
  try {
    const opts = parse(argv)
    scratch = scratchFolder('sdd-check-')
    const ok = await check(opts, scratch)
    if (signalled === 0) {
      verdict('spec-checks', ok)
      return ok ? 0 : 1
    }
  } catch (error) {
    if (error instanceof UsageError) {
      console.error(USAGE)
      return 2
    }
    if (!(error instanceof Stopped)) {
      const reason = oneLine(error instanceof Error ? error.message : String(error))
      console.error(`check-specs: ${text(reason)}`)
      say(`- reason: ${reason}`)
      if (error instanceof InternalError) {
        quoted(error.said).slice(0, MAX_REASON_LINES).forEach(x => say(x))
      }
      verdict('spec-checks', false)
      return 3
    }
  } finally {
    if (scratch !== '') {
      removeFolder(scratch)
    }
  }
  return 128 + signalled
}

/**
 * Is this file being run, not imported? Both sides are resolved, so it is also true when node
 * is told to keep links (--preserve-symlinks-main); when in doubt it runs, since a check that
 * silently does nothing would pass.
 */
function isMain() {
  if (process.argv[1] === undefined) {
    return false
  }
  try {
    return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1])
  } catch {
    return true
  }
}

if (isMain()) {
  process.exitCode = await main(process.argv.slice(2))
}
