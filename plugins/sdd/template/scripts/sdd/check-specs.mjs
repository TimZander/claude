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
// to check a PR without running its code.
//
// Prints `spec-validate: <state>`, `archived-specs: <state>` and `base-pins: <state>`, then as
// its last line `spec-checks: success|failure`. Pins are checked only when they are on
// (package.json "sdd": { "pins": ... }, default true); hashes are compared when the change is
// archived, not here. The CLI's own output is quoted (each line starts with `  | `), so text
// from <rev> never starts a line.
//
// Exit status: 0 success, 1 failure, 2 usage error, 3 internal error, 128+n when signal n
// stopped it (the temporary checkout is removed first).
import { spawn } from 'node:child_process'
import { closeSync, copyFileSync, existsSync, mkdtempSync, openSync, readFileSync, rmSync } from 'node:fs'
import { constants, tmpdir } from 'node:os'
import { dirname, isAbsolute, join } from 'node:path'
import { fileURLToPath } from 'node:url'

/**
 * @typedef {{ dir: string, rev: string, worktree: boolean, archive: boolean }} Options
 * @typedef {{ ok: boolean, out: string }} Result out is bytes, one character each (latin1)
 * @typedef {{ cwd?: string, env?: Record<string, string>, stdio: import('node:child_process').StdioOptions }} RunOptions
 * @typedef {(...args: string[]) => Promise<Result>} Cli
 */

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const CLI = ['node_modules', '@fission-ai', 'openspec', 'bin', 'openspec.js']
const USAGE = 'usage: check-specs.sh [-C <dir>] [--rev <rev> | --worktree] [--no-archive]'
const NOT_INSTALLED = 'OpenSpec is not installed. Installing is a person\'s decision (.claude/sdd-workflow.md), once they have read the branch\'s package.json, package-lock.json, scripts/sdd/ and any .npmrc: `npm ci --ignore-scripts --include=dev`'
const IDENTITY = { GIT_AUTHOR_NAME: 'sdd', GIT_AUTHOR_EMAIL: 'sdd@localhost', GIT_COMMITTER_NAME: 'sdd', GIT_COMMITTER_EMAIL: 'sdd@localhost' }
// No fsmonitor hook: it is a command from the repository's config.
const NO_FSMONITOR = ['-c', 'core.fsmonitor=false']
const RM_RETRIES = 5

class UsageError extends Error {}
/** The check can't run here: exit 3, with the message as the reason. */
class InternalError extends Error {}
/** A signal stopped the check. */
class Stopped extends Error {}

/** The first signal that arrived, or 0. */
let signalled = 0
/** Set while the temporary checkout is removed, which a signal doesn't stop. */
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
/** @param {string} output */
const linesOf = output => (output === '' ? [] : output.replace(/\n$/, '').split('\n'))
/** @param {string} name @param {boolean} ok */
const verdict = (name, ok) => say(`${name}: ${ok ? 'success' : 'failure'}`)

/**
 * Breaks workflow-command syntax (GitHub's `##[` and `::`, Azure Pipelines' `##vso[` in any
 * case) in text that may come from the checked revision.
 * @param {string} line
 */
function neutralise(line) {
  return line.replace(/##\[/g, '#\\u0023[').replace(/##(vso)\[/gi, '#\\u0023$1[').replace(/::/g, ':\\u003a').replace(/\t/g, ' ')
}

/** Prints command output: every line indented, workflow-command syntax broken. @param {string} output */
function quote(output) {
  for (const line of linesOf(output)) {
    say(`  | ${neutralise(line)}`)
  }
}

// --- child processes -------------------------------------------------------------------------

/**
 * Runs a program to its end. A signal stops a Node child at once, but lets git finish, so it
 * never leaves a half-made checkout registered.
 * @param {string} command
 * @param {string[]} args
 * @param {RunOptions} options
 * @returns {Promise<Result>}
 */
function run(command, args, { cwd, env = {}, stdio }) {
  return new Promise((resolve, reject) => {
    if (signalled !== 0 && !cleaning) {
      reject(new Stopped())
      return
    }
    let out = ''
    const child = spawn(command, args, { cwd, env: { ...process.env, ...env }, stdio })
    nodeChild = command === process.execPath ? child : null
    child.stdout?.setEncoding('latin1').on('data', x => { out += x })
    child.on('error', reject)
    child.on('close', code => {
      nodeChild = null
      if (signalled !== 0 && !cleaning) {
        reject(new Stopped())
      } else {
        resolve({ ok: code === 0, out })
      }
    })
  })
}

/**
 * git's standard output (bytes) without its line end, or null when it fails.
 * @param {string | undefined} cwd
 * @param {string[]} args
 * @param {Record<string, string>} [env]
 */
async function git(cwd, args, env) {
  const ran = await run('git', args, { cwd, env, stdio: ['ignore', 'pipe', 'ignore'] })
  return ran.ok ? ran.out.replace(/\r?\n$/, '') : null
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
    const { ok } = await run(process.execPath, args, { ...options, stdio: ['ignore', fd, fd] })
    return { ok, out: readFileSync(log, 'latin1') }
  } finally {
    closeSync(fd)
  }
}

// --- the checks ------------------------------------------------------------------------------

/**
 * @param {string[]} argv
 * @returns {Options}
 */
function parse(argv) {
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
 * index, HEAD and branches are never touched.
 * @param {string} root
 * @param {string} scratch
 * @returns {Promise<string | null>} null when it can't be read
 */
async function worktreeCommit(root, scratch) {
  const named = await git(root, ['rev-parse', '--git-path', 'index'])
  if (named === null) {
    return null
  }
  // Relative in the main worktree; absolute in a linked one.
  const real = isAbsolute(text(named)) ? text(named) : join(root, text(named))
  const index = join(scratch, 'index')
  if (existsSync(real)) {
    copyFileSync(real, index)
  }
  const env = { GIT_INDEX_FILE: index }
  if (await git(root, [...NO_FSMONITOR, 'add', '-A', '.'], env) === null) {
    return null
  }
  const tree = await git(root, [...NO_FSMONITOR, 'write-tree'], env)
  if (tree === null) {
    return null
  }
  const head = await git(root, ['rev-parse', '--verify', '--quiet', '--end-of-options', 'HEAD'])
  const parent = head === null ? [] : ['-p', head]
  return git(root, ['commit-tree', ...parent, '-m', 'sdd: working tree', tree], IDENTITY)
}

/**
 * Archives every active change in the checkout, then validates the specs that gives.
 * @param {string} checkout
 * @param {string} log
 * @param {Cli} cli
 * @returns {Promise<boolean>}
 */
async function checkArchived(checkout, log, cli) {
  const fd = openSync(log, 'w')
  /** @type {Result} */
  let active
  try {
    active = await run(process.execPath, [join(SCRIPT_DIR, 'sdd-archive.mjs'), 'active', '-C', checkout], { stdio: ['ignore', 'pipe', fd] })
  } finally {
    closeSync(fd)
  }
  if (!active.ok) {
    quote(readFileSync(log, 'latin1'))
    verdict('archived-specs', false)
    return false
  }
  const changes = linesOf(active.out)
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
 * Pins, read from the commit with this checkout's parsers. The verdict line comes from
 * sdd-specs.mjs; its other lines start with `- `.
 * @param {string} root
 * @param {string} commit
 * @param {string} log
 * @returns {Promise<boolean>}
 */
async function checkPins(root, commit, log) {
  const pins = await logged(log, [join(SCRIPT_DIR, 'sdd-specs.mjs'), 'check', '-C', root, '--cli-root', root, '--rev', commit])
  const lines = linesOf(pins.out)
  const kept = lines.filter(x => /^(- |base-pins: )/.test(x))
  kept.forEach(x => say(x))
  if (!pins.ok) {
    if (kept.length === 0) {
      verdict('base-pins', false)
    }
    lines.filter(x => x.startsWith('sdd-specs: ')).forEach(x => say(neutralise(x.replace('sdd-specs: ', '- '))))
  }
  return pins.ok
}

/**
 * @param {Options} opts
 * @param {string} scratch
 * @returns {Promise<boolean>} whether every check passed
 */
async function check(opts, scratch) {
  const top = await git(undefined, ['-C', opts.dir, 'rev-parse', '--show-toplevel'])
  if (top === null) {
    throw new InternalError(`${opts.dir} is not a git repository`)
  }
  const root = text(top)
  const rev = opts.worktree ? 'the working tree' : opts.rev || 'HEAD'
  const commit = opts.worktree
    ? await worktreeCommit(root, scratch)
    : await git(root, ['rev-parse', '--verify', '--quiet', '--end-of-options', `${rev}^{commit}`])
  if (commit === null) {
    throw new InternalError(opts.worktree ? 'cannot read the working tree' : `${rev} is not a commit`)
  }
  // A git hook (pre-commit, say) sets GIT_INDEX_FILE to the user's index; --worktree has read it
  // above. From here on git works only in checkouts with indexes of their own, so it must never
  // be pointed at that one.
  delete process.env.GIT_INDEX_FILE
  const cliFile = join(root, ...CLI)
  if (!existsSync(cliFile)) {
    throw new InternalError(NOT_INSTALLED)
  }
  const tracked = await git(root, ['ls-tree', '--name-only', '--end-of-options', commit, 'node_modules'])
  if (tracked === null) {
    throw new InternalError(`cannot list the files of ${rev}`)
  }
  if (tracked !== '') {
    say(`- ${bytes(rev)} tracks node_modules/: refusing to check it`)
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
    if (await git(root, ['-c', 'core.hooksPath=/dev/null', ...NO_FSMONITOR, 'worktree', 'add', '-q', '--detach', '--end-of-options', checkout, commit]) === null) {
      throw new InternalError(`cannot check out ${rev}`)
    }
    const now = await cli('validate', '--all', '--strict', '--no-interactive')
    quote(now.out)
    verdict('spec-validate', now.ok)
    if (!opts.archive) {
      say('archived-specs: skipped')
      say('base-pins: skipped')
      return now.ok
    }
    // Every check runs, whatever the ones before it said.
    const archived = await checkArchived(checkout, log, cli)
    const pinned = await checkPins(root, commit, log)
    return now.ok && archived && pinned
  } finally {
    cleaning = true
    await git(root, ['worktree', 'remove', '--force', checkout])
  }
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
  process.stdout.on('error', error => {
    if (/** @type {NodeJS.ErrnoException} */ (error).code !== 'EPIPE') {
      process.exitCode = 3
    }
  })
  let scratch = ''
  try {
    const opts = parse(argv)
    scratch = mkdtempSync(join(tmpdir(), 'sdd-check-'))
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
      const reason = error instanceof Error ? error.message : String(error)
      console.error(`check-specs: ${reason}`)
      say(`- reason: ${bytes(reason)}`)
      verdict('spec-checks', false)
      return 3
    }
  } finally {
    if (scratch !== '') {
      rmSync(scratch, { recursive: true, force: true, maxRetries: RM_RETRIES })
    }
  }
  return 128 + signalled
}

const status = await main(process.argv.slice(2))
process.exitCode ||= status
