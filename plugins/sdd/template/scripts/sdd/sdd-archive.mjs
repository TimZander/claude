// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// Archive helpers for the OpenSpec change lifecycle: an archive PR holds only
// the output of `openspec archive`. It needs no code review once it is verified
// mechanical; the repository's own branch protection and policies still apply,
// required approvals included, unless `archiveBypassReviewers` lets an Azure
// DevOps archive PR complete past a minimum-reviewer count.
//
// Run it as `bash scripts/sdd/sdd-archive.sh`, which only starts this file: CI, the skills and
// the other scripts call that name. It is Node because Git Bash on Windows starts processes
// slowly, and verify in bash started over 70 of them.
//
//   bash sdd-archive.sh active  [-C <dir>]
//       Active change names (folders in openspec/changes/ other than archive/),
//       one per line, in ascending byte order: the order they are archived in.
//       Fails when a name isn't [A-Za-z0-9][A-Za-z0-9._-]*, so no folder name
//       can reach the CLI as an option, or breaks the repository's stricter
//       rule ("sdd": { "changeNames": "lowercase" } in package.json).
//
//   bash sdd-archive.sh run     [-C <dir>]
//       Archives every active change in that order. Stops at the first failure.
//
//   bash sdd-archive.sh verify  [-C <dir>] --base <rev> --result <rev>
//       Is <result> a mechanical archive of <base>? True when every folder it
//       adds under openspec/changes/archive/ archives a change active on <base>,
//       re-running `openspec archive` for those changes on <base> reproduces
//       <result>'s openspec/ tree exactly (every file counts: ignore rules don't
//       apply), and nothing outside openspec/ changed. A reproduction that fails is
//       a failure, never a match.
//       Right before each archive, in that order, the change's base pins must
//       match the main specs as they are at that moment (unless pins are off in
//       package.json). Unfinished tasks don't fail it: the change is archived as
//       it merged, and each change with any gets a `- note: ` line, printed
//       before the problems (copy them into the archive PR's body).
//       Last line, on every exit path: `archive-mechanical: success|failure|
//       not-an-archive-pr`, preceded by `- compared base <sha> with result <sha>`
//       when a comparison ran. Every other line on standard output starts with `- ` or
//       `  | `, so text from the PR (paths, folder names, CLI output) never starts a line.
//       The OpenSpec CLI always comes from this checkout's node_modules.
//
// Reading a GitHub CI log's verdict is sdd-verdict.sh's, installed on GitHub only.
//
// Exit status: 0 success (or not-an-archive-pr, or no active change), 1 failure,
// 2 usage error, 3 internal error, 128+n when signal n stopped it.
//
// Text from git, the CLI and folder names is handled as bytes, one character each (latin1), and
// written back the same way: decoding it as UTF-8 would turn every invalid byte into the same
// character, so two different names could compare equal. bytes() and text() convert.
import { spawnSync } from 'node:child_process'
import { closeSync, existsSync, mkdtempSync, openSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const CHANGES = 'openspec/changes'
const ARCHIVE = `${CHANGES}/archive`
const CLI = ['node_modules', '@fission-ai', 'openspec', 'bin', 'openspec.js']
const NOT_INSTALLED = 'OpenSpec is not installed. Installing is a person\'s decision (.claude/sdd-workflow.md), once they have read the branch\'s package.json, package-lock.json, scripts/sdd/ and any .npmrc: `npm ci --ignore-scripts --include=dev`'
const USAGE = `usage: sdd-archive.sh active [-C <dir>]
       sdd-archive.sh run    [-C <dir>]
       sdd-archive.sh verify [-C <dir>] --base <rev> --result <rev>`
const MAX_QUOTED_LINES = 3
const MAX_CLI_LINES = 5
const RENAME_TRIES = 10
const RENAME_WAIT_MS = 100

/**
 * @typedef {{ out: (line: string) => void, err: (line: string) => void, signal?: () => number }} Io
 *   out and err take one line of bytes (latin1); signal is the number of a signal that arrived, or 0
 * @typedef {{ status: number, output: string }} Result status is -1 when it didn't run or was killed
 * @typedef {{ change: string, folder: string }} Archived
 */

/** Stops the run with an exit status, once the reason is printed. */
class Stop extends Error {
  /** @param {number} status */
  constructor(status) {
    super(`exit ${status}`)
    this.status = status
  }
}

/** @param {string} s */
const bytes = s => Buffer.from(s, 'utf8').toString('latin1')
/** @param {string} s */
const text = s => Buffer.from(s, 'latin1').toString('utf8')
/** @param {unknown} error */
const messageOf = error => bytes(error instanceof Error ? error.message : String(error))

/**
 * Breaks workflow-command syntax in text from the repo: GitHub's `##[` and `::`, and Azure
 * Pipelines' `##vso[` (in any case).
 * @param {string} line
 */
export function neutralise(line) {
  return line.replace(/##\[/g, '#\\u0023[').replace(/##(vso)\[/gi, '#\\u0023$1[').replace(/::/g, ':\\u003a')
}

/**
 * Output as lines, without the line breaks at its end or any NUL.
 * @param {string} output
 * @returns {string[]}
 */
export function linesOf(output) {
  const trimmed = output.replaceAll('\0', '').replace(/\n+$/, '')
  return trimmed === '' ? [] : trimmed.split('\n')
}

/** @param {string} line */
const isBlank = line => /^[ \t\r\v\f]*$/.test(line)
/** @param {string} line */
const quoted = line => `  | ${line}`
/** The first non-empty lines of a failed step's output, quoted. @param {string} output */
const firstLines = output => linesOf(output).filter(x => x !== '').slice(0, MAX_QUOTED_LINES).map(quoted)

/**
 * A failed gate's output as problem lines: its own become `- ` lines; anything else it printed (a
 * stack trace, say) is quoted. A gate that fails without a problem line still gets a reason.
 * @param {string} change
 * @param {string} output
 * @returns {string[]}
 */
export function gateProblems(change, output) {
  const lines = linesOf(output).filter(x => !isBlank(x)).map(x => x.replace(/^sdd-specs: /, '- '))
    .map(x => (x.startsWith('- ') ? x : quoted(x)))
  return lines.some(x => x.startsWith('- ')) ? lines : [`- the base-pin gate failed for ${change}`, ...lines]
}

/**
 * Ascending byte order, as `LC_ALL=C sort`: each character is one byte here.
 * @param {string} a
 * @param {string} b
 */
const byteOrder = (a, b) => (a < b ? -1 : a > b ? 1 : 0)

// --- child processes -------------------------------------------------------------------------

/**
 * The environment for child processes. A git hook (pre-commit, say) runs this with
 * GIT_INDEX_FILE set to the user's index. The checkouts below have indexes of their own, so git
 * must never be pointed at that one.
 */
function childEnv() {
  const env = { ...process.env, OPENSPEC_TELEMETRY: '0' }
  delete env.GIT_INDEX_FILE
  return env
}

/**
 * Runs git and returns its standard output; its errors go to ours, or nowhere with quiet.
 * @param {string[]} args
 * @param {{ quiet?: boolean }} [options]
 * @returns {Result}
 */
function git(args, { quiet = false } = {}) {
  const run = spawnSync('git', args, {
    env: childEnv(), encoding: 'latin1', maxBuffer: Infinity, stdio: ['ignore', 'pipe', quiet ? 'ignore' : 'inherit'],
  })
  return { status: run.status ?? -1, output: run.stdout ?? '' }
}

/**
 * Runs a program with its output and errors in one file, so they stay in the order they were
 * written, and returns them.
 * @param {string} log a scratch file
 * @param {string} command
 * @param {string[]} args
 * @param {string} [cwd]
 * @returns {Result}
 */
function merged(log, command, args, cwd) {
  const fd = openSync(log, 'w')
  let run
  try {
    run = spawnSync(command, args, { cwd, env: childEnv(), stdio: ['ignore', fd, fd] })
  } finally {
    closeSync(fd)
  }
  const output = readFileSync(log, 'latin1')
  return { status: run.status ?? -1, output: run.error ? `${output}\n${messageOf(run.error)}` : output }
}

/**
 * Renames a folder. On Windows, a virus scanner or indexer holding one of its new files open
 * makes that fail for a moment, so there it is tried again.
 * @param {string} from
 * @param {string} to
 */
function rename(from, to) {
  for (let tries = 1; ; tries++) {
    try {
      renameSync(from, to)
      return
    } catch (error) {
      const code = /** @type {NodeJS.ErrnoException} */ (error).code ?? ''
      if (process.platform !== 'win32' || tries >= RENAME_TRIES || !['EPERM', 'EACCES', 'EBUSY'].includes(code)) {
        throw error
      }
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, RENAME_WAIT_MS)
    }
  }
}

/** Names in a folder, as `ls` lists them: no dot files, none if it isn't there. @param {string} dir */
function listed(dir) {
  try {
    return readdirSync(dir).filter(x => !x.startsWith('.'))
  } catch {
    return []
  }
}

// --- commands ----------------------------------------------------------------------------------

/** One run of this script: where it prints, and whether a verdict is still owed. */
class Archiver {
  /**
   * @param {Io} io
   * @param {string} dir
   */
  constructor(io, dir) {
    this.io = io
    this.dir = dir
    this.verifying = false
    this.verdictPrinted = false
  }

  /** @param {string} message @returns {never} */
  internal(message) {
    this.io.err(`sdd-archive: ${message}`)
    if (this.verifying) {
      this.io.out(neutralise(`- reason: ${message}`))
    }
    throw new Stop(3)
  }

  /** @param {string} state */
  verdict(state) {
    this.verdictPrinted = true
    this.io.out(`archive-mechanical: ${state}`)
  }

  /**
   * Stops the run if a signal arrived. Children are waited for without the event loop, so a
   * signal is only seen when the loop gets a turn, here.
   */
  async checkSignal() {
    await new Promise(resolve => setImmediate(resolve))
    const signal = this.io.signal?.() ?? 0
    if (signal !== 0) {
      throw new Stop(128 + signal)
    }
  }

  root() {
    const { status, output } = git(['-C', this.dir, 'rev-parse', '--show-toplevel'])
    return status === 0 ? text(output.replace(/\n+$/, '')) : this.internal(`${bytes(this.dir)} is not a git repository`)
  }

  /**
   * sdd-config.mjs and the repository's change-name rule, from this checkout's package.json
   * (never the PR's). Imported here, not at the top, so verify still ends with a verdict when
   * that file is missing or broken.
   */
  async names() {
    try {
      const config = await import('./sdd-config.mjs')
      return { ...config, rule: config.readConfig().changeNames }
    } catch (error) {
      this.io.err(`sdd-config: ${messageOf(error)}`)
      return this.internal('invalid sdd settings in package.json')
    }
  }

  /**
   * The active changes in a working tree, in archive order, and whether every name is valid.
   * @param {string} root
   * @returns {Promise<{ names: string[], ok: boolean }>}
   */
  async active(root) {
    const { isValidChangeName, rule } = await this.names()
    const folders = existsSync(join(root, CHANGES))
      ? readdirSync(join(root, CHANGES), { withFileTypes: true })
        .filter(x => x.name !== 'archive' && !x.name.startsWith('.'))
        // A link to a folder counts. Only a link is looked up by name: a name that isn't valid
        // UTF-8 can't be, and must be refused below, not skipped.
        .filter(x => x.isDirectory() || (x.isSymbolicLink() && statSync(join(root, CHANGES, x.name), { throwIfNoEntry: false })?.isDirectory()))
        .map(x => bytes(x.name)).sort(byteOrder)
      : []
    const bad = folders.filter(x => !isValidChangeName(x, rule))
    for (const name of bad) {
      // As JSON where it holds anything unusual, so a line break in it can't start a line.
      const shown = /^[A-Za-z0-9._-]+$/.test(name) ? name : JSON.stringify(name)
      this.io.err(neutralise(`sdd-archive: not a valid change name: ${shown}`))
    }
    return { names: folders.filter(x => !bad.includes(x)), ok: bad.length === 0 }
  }

  async cmdActive() {
    const { names, ok } = await this.active(this.root())
    names.forEach(x => this.io.out(x))
    return ok ? 0 : 1
  }

  async cmdRun() {
    const root = this.root()
    const { names, ok } = await this.active(root)
    if (!ok) {
      return 1
    }
    if (names.length === 0) {
      this.io.out('no active change')
      return 0
    }
    const cli = join(root, ...CLI)
    if (!existsSync(cli)) {
      this.io.err(`sdd-archive: ${NOT_INSTALLED}`)
      return 1
    }
    for (const name of names) {
      await this.checkSignal()
      this.io.out(`archiving ${name}`)
      const { status } = spawnSync(process.execPath, [cli, 'archive', name, '--yes'], {
        cwd: root, env: childEnv(), stdio: ['ignore', 'inherit', 'inherit'],
      })
      if (status !== 0) {
        this.io.err(`sdd-archive: \`openspec archive ${name}\` failed; later changes were not archived`)
        return 1
      }
    }
    return 0
  }

  /**
   * Folders directly under dir at a commit. A failing git is never read as "no folders".
   * @param {string} root
   * @param {string} commit
   * @param {string} dir
   * @returns {string[]}
   */
  foldersAt(root, commit, dir) {
    const { status, output } = git(['-C', root, 'ls-tree', '-d', '--name-only', '--end-of-options', commit, `${dir}/`])
    if (status !== 0) {
      this.internal(`git ls-tree ${commit} ${dir}/ failed, so what it holds is unknown`)
    }
    return linesOf(output).map(x => (x.startsWith(`${dir}/`) ? x.slice(dir.length + 1) : x)).sort(byteOrder)
  }

  /**
   * @param {string} root
   * @param {string} rev
   * @param {string} what
   */
  commit(root, rev, what) {
    const { status, output } = git(['-C', root, 'rev-parse', '--verify', '--quiet', '--end-of-options', `${rev}^{commit}`])
    return status === 0 ? output.trim() : this.internal(`${what} is not a commit`)
  }

  /**
   * @param {string} baseRev
   * @param {string} resultRev
   */
  async cmdVerify(baseRev, resultRev) {
    this.verifying = true
    const root = this.root()
    const base = this.commit(root, baseRev, 'base')
    const result = this.commit(root, resultRev, 'result')

    const before = new Set(this.foldersAt(root, base, ARCHIVE))
    const added = this.foldersAt(root, result, ARCHIVE).filter(x => !before.has(x))
    if (added.length === 0) {
      this.io.out(`- compared base ${base} with result ${result}`)
      this.verdict('not-an-archive-pr')
      return 0
    }

    const { archivedChangeName, isValidChangeName, rule } = await this.names()
    const active = new Set(this.foldersAt(root, base, CHANGES).filter(x => x !== 'archive' && isValidChangeName(x, rule)))
    /** @type {string[]} */
    let problems = []
    /** @type {Map<string, string>} change → its archive folder */
    const archived = new Map()
    for (const folder of added) {
      const change = archivedChangeName(folder, active, rule)
      if (change === null) {
        problems.push(`- ${folder} is not a dated archive folder of a valid change name`)
      } else if (!active.has(change)) {
        problems.push(`- ${folder} archives ${change}, which is not an active change on the base`)
      } else if (archived.has(change)) {
        problems.push(`- ${change} is archived more than once`)
      } else {
        archived.set(change, folder)
      }
    }

    // A failed diff must never read as "nothing outside".
    const diff = git(['-C', root, 'diff', '--no-renames', '--name-only', '--end-of-options', base, result])
    if (diff.status !== 0) {
      this.internal(`git diff ${base} ${result} failed, so what the PR changes outside openspec/ is unknown`)
    }
    problems.push(...linesOf(diff.output).filter(x => x !== '' && !x.startsWith('openspec/')).map(x => `- changed outside openspec/: ${x}`))

    if (problems.length === 0) {
      if (!existsSync(join(root, ...CLI))) {
        this.internal(NOT_INSTALLED)
      }
      const changes = [...archived].map(([change, folder]) => ({ change, folder })).sort((a, b) => byteOrder(a.change, b.change))
      // The gate's notes (unfinished tasks) come back apart from the problems, so no line in
      // them can hide or stand in for a problem.
      const { status, lines, notes } = await this.reproduce(root, base, result, changes)
      notes.filter(x => x.startsWith('- note: ')).forEach(x => this.io.out(neutralise(x)))
      problems = lines.filter(x => x !== '')
      // Its status counts as much as its lines: a reproduction that failed part way must never
      // leave a partial tree to pass for a match. 3 is this checkout failing (git, the file
      // system), not a verdict on the PR.
      if (status === 3) {
        problems.forEach(x => this.io.out(neutralise(x)))
        this.internal('cannot re-run the archives in this checkout')
      }
      if (status !== 0 && !problems.some(x => x.startsWith('- '))) {
        problems.push('- re-running the archives on the base failed')
      }
    }

    problems.forEach(x => this.io.out(neutralise(x)))
    this.io.out(`- compared base ${base} with result ${result}`)
    this.verdict(problems.length === 0 ? 'success' : 'failure')
    return problems.length === 0 ? 0 : 1
  }

  /**
   * Re-runs the archives on a checkout of base and compares its openspec/ tree with result's.
   * Adds a problem line for each difference, none on a match. Its status is 0 on a match, 1 when
   * the result isn't a faithful archive, 3 when this checkout can't do the reproduction (each
   * failure adds its reason first). A problem with the PR found before this checkout failed keeps
   * the 1, so it is never mistaken for a local failure to retry.
   * @param {string} root
   * @param {string} base
   * @param {string} result
   * @param {Archived[]} changes
   * @returns {Promise<{ status: number, lines: string[], notes: string[] }>}
   */
  async reproduce(root, base, result, changes) {
    /** @type {string[]} */
    const lines = []
    /** @type {string[]} */
    const notes = []
    let status = 0
    const done = (/** @type {number} */ s) => ({ status: s, lines, notes })
    // This checkout failed: its reason, then what the tool said.
    const failedHere = (/** @type {string} */ reason, /** @type {string[]} */ said) => {
      lines.push(reason, ...said)
      return done(status === 0 ? 3 : 1)
    }
    let scratch
    try {
      scratch = mkdtempSync(join(tmpdir(), 'sdd-archive-'))
    } catch {
      return failedHere('- cannot make a scratch directory', [])
    }
    const checkout = join(scratch, 'base')
    const log = join(scratch, 'log')
    try {
      await this.checkSignal()
      // No hooks: a post-checkout hook could write files (ignored ones too) into the reproduction.
      const add = merged(log, 'git', ['-C', root, '-c', 'core.hooksPath=/dev/null', 'worktree', 'add', '-q', '--detach', '--end-of-options', checkout, base])
      if (add.status !== 0) {
        await this.checkSignal()
        return failedHere('- cannot check out the base:', firstLines(add.output))
      }

      for (const { change, folder } of changes) {
        // Pins, against the main specs as the archives before it left them. A passing gate
        // prints only notes (unfinished tasks).
        const gate = merged(log, process.execPath, [join(SCRIPT_DIR, 'sdd-specs.mjs'), 'gate', '--cli-root', root, '--dir', checkout, '--change', change])
        await this.checkSignal()
        if (gate.status === 0) {
          notes.push(...linesOf(gate.output))
        } else if (gate.status === 1) {
          lines.push(...gateProblems(change, gate.output))
          status = 1
        } else {
          // 2 (usage), 3 (internal) or killed: the gate couldn't run here.
          return failedHere(`- the base-pin gate could not run for ${change}:`,
            linesOf(gate.output).filter(x => !isBlank(x)).slice(0, MAX_QUOTED_LINES).map(quoted))
        }

        const before = new Set(listed(join(checkout, ARCHIVE)))
        const archive = merged(log, process.execPath, [join(root, ...CLI), 'archive', change, '--yes'], checkout)
        await this.checkSignal()
        if (archive.status !== 0) {
          lines.push(`- \`openspec archive ${change}\` fails on the base:`,
            ...linesOf(archive.output).filter(x => x !== '').slice(-MAX_CLI_LINES).map(quoted))
          return done(1)
        }
        // The archive folder carries today's date; give it the result's name. The new folder is
        // the one that wasn't there before this archive.
        const made = listed(join(checkout, ARCHIVE)).filter(x => !before.has(x))
        if (made.length !== 1) {
          lines.push(`- \`openspec archive ${change}\` did not add exactly one archive folder`)
          return done(1)
        }
        if (made[0] !== folder) {
          try {
            rename(join(checkout, ARCHIVE, made[0]), join(checkout, ARCHIVE, folder))
          } catch (error) {
            return failedHere(`- cannot rename the archive folder of ${change} to ${folder}:`, firstLines(messageOf(error)))
          }
        }
      }

      // -f: no ignore rule (.gitignore, info/exclude, core.excludesFile; bin/, packages/...)
      // may drop a file the archives wrote: the comparison is with all a faithful archive holds.
      const staged = merged(log, 'git', ['-C', checkout, 'add', '-A', '-f', '--', 'openspec'])
      await this.checkSignal()
      if (staged.status !== 0) {
        return failedHere('- cannot stage the reproduced openspec/:', firstLines(staged.output))
      }
      const tree = merged(log, 'git', ['-C', checkout, 'write-tree', '--prefix=openspec/'])
      await this.checkSignal()
      if (tree.status !== 0) {
        return failedHere('- cannot read the reproduced openspec/:', firstLines(tree.output))
      }
      const got = tree.output.trim()
      const want = git(['-C', root, 'rev-parse', '--verify', '--end-of-options', `${result}:openspec`])
      if (want.status !== 0 || got !== want.output.trim()) {
        lines.push('- re-running the archives on the base does not reproduce the result\'s openspec/:')
        const stat = git(['-C', root, 'diff', '--stat', '--end-of-options', got, want.output.trim()], { quiet: true })
        lines.push(...linesOf(stat.output).map(quoted))
        status = 1
      }
      return done(status)
    } finally {
      git(['-C', root, 'worktree', 'remove', '--force', checkout], { quiet: true })
      try {
        rmSync(scratch, { recursive: true, force: true, maxRetries: 5 })
      } catch {
        // Left in the temporary folder: never a reason to change the verdict.
      }
    }
  }
}

// --- the command line --------------------------------------------------------------------------

/**
 * The --base and --result of verify's arguments, or null if they aren't exactly that.
 * @param {string[]} args
 * @returns {{ base: string, result: string } | null}
 */
function verifyArgs(args) {
  const revs = { base: '', result: '' }
  for (let i = 0; i < args.length; i += 2) {
    const key = args[i] === '--base' ? 'base' : args[i] === '--result' ? 'result' : null
    if (key === null || i + 1 >= args.length) {
      return null
    }
    revs[key] = args[i + 1]
  }
  return revs.base !== '' && revs.result !== '' ? revs : null
}

/**
 * Writes a whole line of bytes before returning, so lines keep their order with each other and
 * with a child's output. A reader that went away is no reason to stop: the cleanup still runs.
 * @param {number} fd
 * @param {string} line
 */
function writeLine(fd, line) {
  let rest = Buffer.from(`${line}\n`, 'latin1')
  while (rest.length > 0) {
    try {
      rest = rest.subarray(writeSync(fd, rest))
    } catch (error) {
      if (/** @type {NodeJS.ErrnoException} */ (error).code !== 'EAGAIN') {
        return
      }
    }
  }
}

/**
 * The command line: its exit status, its lines written with io.out and io.err.
 * @param {string[]} argv
 * @param {Io} [io]
 * @returns {Promise<number>}
 */
export async function run(argv, io = { out: x => writeLine(1, x), err: x => writeLine(2, x) }) {
  const [command, ...args] = argv
  let dir = '.'
  if (args[0] === '-C') {
    dir = args[1] ?? ''
    args.splice(0, 2)
  }
  const revs = command === 'verify' ? verifyArgs(args) : null
  const valid = dir !== '' && (revs !== null || (['active', 'run'].includes(command) && args.length === 0))
  if (!valid) {
    io.err(USAGE)
    return 2
  }
  const archiver = new Archiver(io, dir)
  let status = 3
  try {
    if (revs !== null) {
      status = await archiver.cmdVerify(revs.base, revs.result)
    } else {
      status = command === 'run' ? await archiver.cmdRun() : await archiver.cmdActive()
    }
  } catch (error) {
    if (error instanceof Stop) {
      status = error.status
    } else {
      io.err(`sdd-archive: ${messageOf(error)}`)
      if (archiver.verifying && !archiver.verdictPrinted) {
        io.out(neutralise(`- reason: ${linesOf(messageOf(error))[0] ?? 'unknown'}`))
      }
    }
  }
  // verify always ends with a verdict line, whatever stopped it.
  if (archiver.verifying && !archiver.verdictPrinted) {
    archiver.verdict('failure')
  }
  return status
}

function isMain() {
  try {
    return process.argv[1] !== undefined && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
  } catch {
    return false
  }
}

if (isMain()) {
  let received = 0
  for (const signal of /** @type {const} */ (['SIGINT', 'SIGTERM', 'SIGHUP'])) {
    process.on(signal, (_, number) => { received ||= number })
  }
  process.exitCode = await run(process.argv.slice(2), {
    out: x => writeLine(1, x), err: x => writeLine(2, x), signal: () => received,
  })
}
