// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// /sdd:archive-pr on Azure DevOps: finds, opens and merges archive PRs with `az`. The decisions
// are sdd-azure.mjs's; this script fetches what they need, and runs them in order. Run it from
// a clean checkout of the default branch's tip: its scripts and settings are the ones that
// judge, never the PR's.
//
// Run it as `bash scripts/sdd/sdd-azure-pr.sh`, which only starts this file, and ends `merge` with
// its state line even when node can't. It is Node because Git Bash on Windows starts processes
// slowly, and a merge in bash started about 60 of them.
//
//   bash sdd-azure-pr.sh find  --default <branch>
//       Prints `pr=<id>` for each open archive PR from this repository's own branches, or
//       `pr=none`. It reads the list past the first page too, which must be empty: a page
//       Azure DevOps cut shorter than asked for is never read as the whole list.
//
//   bash sdd-azure-pr.sh open  --default <branch> --source <branch> --title <text>
//                              --description-file <file>
//       Opens the PR through the REST API, the description sent as JSON (at most 4000
//       characters), never with auto-complete: it isn't pinned to a commit. Prints `pr=<id>`.
//
//   bash sdd-azure-pr.sh merge --default <branch> --pr <id> [--no-merge] [--bypass-reviewers]
//                              [--message <text>]
//       1. Checks this checkout is clean and at the default branch's tip, and that npm's record
//          of the install in node_modules matches the tip's package-lock.json (sdd-azure.mjs
//          installed), so an OpenSpec CLI that a PR branch's `npm ci` installed isn't the one
//          that verifies. It reads npm's records, not the files: code that rewrote node_modules
//          in place isn't caught. On a mismatch: `npm ci --ignore-scripts --include=dev` in this
//          clean checkout of the tip, from the tip's lock (reviewed when it merged): the one
//          install /sdd:archive-pr runs itself.
//       2. Reads the PR (sdd-azure.mjs pr), and fetches its head into a ref of this run's own,
//          refs/sdd/archive-pr-<id>-<pid>, deleted on exit (see below); waits while the merge is
//          being computed, while the PR still names an older head than its branch, or while
//          its merge was computed against another commit than the tip (lastMergeTargetCommit).
//       3. Checks the head is based on the tip: an archive branch behind the default branch
//          can't be verified against it. Before that last wait too: Azure DevOps doesn't
//          recompute the merge of a PR that is behind until something is pushed to it.
//       4. Runs sdd-archive.mjs verify --base <tip> --result <head> from this checkout, and
//          goes on only when it exits 0, its last non-empty line is `archive-mechanical:
//          success` and the one before it `- compared base <tip> with result <head>`. This
//          re-run is the gate:
//          CI on Azure DevOps runs the PR's own scripts. verify unable to run (exit 2 or more:
//          OpenSpec not installed, say) ends `failed`, not a verdict on the PR.
//       5. Stops here with --no-merge or `"autoMerge": false`.
//       6. Reads the policies, waiting while a build is queued or running.
//       7. Right before completing, reads the PR, its policies, the branch's policy
//          configurations, the default branch's tip and the PR's branch on origin again (a
//          push since the verify, which Azure DevOps may not name as the PR's head yet, ends
//          `refused`, unless origin is a mirror that hasn't copied it yet), and builds the body
//          with sdd-azure.mjs complete-body: pinned to <head> (lastMergeSourceCommit), with the merge
//          strategy the branch's policies allow, deleting the source branch
//          (`deleteSourceBranch`) when it is an `archive/` branch, and a bypass only as
//          complete-body allows one. Where only a rebase is allowed, a branch with a merge
//          commit is `refused`: a rebase drops that commit, so what lands could differ from
//          what was verified. A build queued again since step 6 ends `timeout`: run
//          again once it finishes.
//          The API pins only the source, so the target is checked here instead: the tip must
//          still be <tip>, and Azure DevOps must have computed the PR's merge against <tip>
//          (lastMergeTargetCommit). A push to the default branch in the seconds between this
//          read and the PATCH isn't caught until step 8, as `unverified`.
//       8. Completes the PR with a PATCH to the repository's pullrequests/<id> (az rest), then
//          reads it until it is completed, and confirms both the source commit (<head>) and the
//          target commit (<tip>) it merged.
//       Once its arguments are accepted, the last line on every exit path is
//       `archive-pr: <state>`, one of
//         completed    merged, pinned, and both commits confirmed
//         verified     the archive is mechanical; not completed (--no-merge, autoMerge false)
//         behind       the PR's branch is behind the default branch, the tip moved, or the PR's
//                      merge is being recomputed or was computed against another commit: merge
//                      the default branch into the branch if it is behind, push, and run again
//                      (or, where the policies only allow a rebase, make the archive again on a
//                      new branch); otherwise just run again
//         review       only reviewer policies are unmet, still waiting for approvals: it needs
//                      one, from the reviewers a "Required reviewers" policy names when one is
//                      unmet (a vote rejecting it is `refused`; --bypass-reviewers never skips
//                      a Required reviewers policy)
//         refused      the PR can't be adopted, or verify, a reviewer, the policies or the
//                      settings refuse it, or it could only be rebased and has a merge commit
//         timeout      still waiting on Azure DevOps (a merge, a build, the completion), or for
//                      the PR's merge to be computed against the tip
//         unverified   completed, but with a source or target commit other than the verified
//                      ones: the owner must review what landed
//         failed       an az call, git, a helper or this checkout failed (node_modules not
//                      installed from the tip's lock file, verify unable to run, for two)
//       Once the PATCH is sent, the verified commit is kept in this repository as the run's
//       ref, named in the output, unless the run ends `completed`: completing deletes the
//       source branch when it is an `archive/` branch.
//
// Every mode first checks that node and az are installed, and warns when az's azure-devops
// extension isn't (az may install it on first use, but can't ask: it gets no standard input).
// open and merge call the REST API with `az rest`, which needs `az login`: a PAT alone isn't
// enough. Options belong to a mode, each given once. Branch names follow sdd-azure.mjs's rule:
// [A-Za-z0-9._/-], starting with a letter or digit, without `..`, `//`, a trailing `/` or `.lock`.
//
// Environment: SDD_AZ_WAIT_MERGE (default 120), SDD_AZ_WAIT_POLICIES (1200) and
// SDD_AZ_WAIT_COMPLETE (120) are the longest waits in seconds, the az calls in them included (one
// that is running ends first; 0: don't wait); SDD_AZ_WAIT_CALL (300, at least 1) the longest that
// one call to az or git may take, before it is ended and the run with it, as `failed`; SDD_AZ_POLL
// (10, at least 1) the pause between tries. Each is at most 86400. az is told to write UTF-8 (see
// findAz and azJson), so non-ASCII names reach the helpers intact on Windows, where it otherwise
// writes in the system's code page.
//
// A signal ends the az or git call running at that moment, then the run, as `failed` (1). Only
// verify, and the request that completes or opens the PR, are left to end first. After the PATCH
// was sent it says that the PR may have merged, as every `failed` after it does unless Azure
// DevOps refused it, its merge failed, or az wasn't signed in. sdd-azure-pr.sh notes a
// signal in its folder SDD_AZURE_PR_NOTES, for one that node misses: while it starts, or any but
// Ctrl+C on Windows. If node itself is killed or crashes, sdd-azure-pr.sh reads there what had
// been sent, says what may have happened, and deletes what the run left, except the ref once the
// PATCH was being sent. If sdd-azure-pr.sh is killed, this ends the run as a signal does:
// SDD_AZURE_PR_PIPE names the pipe that it holds the other end of.
//
// Exit status: 0 completed or verified, or find/open done; 1 any other state, or find/open
// failed (an az call, or a list of open PRs that may be cut short); 2 usage error. No other
// status.
import { spawn, spawnSync } from 'node:child_process'
import { accessSync, closeSync, constants, mkdirSync, openSync, readFileSync, readSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { basename, dirname, join, posix, win32 } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { findBash, isInside, realPath } from './bash.mjs'
import { gitFromPathOnly, linesOf, scratchFolder, writeLine } from './sdd-archive.mjs'
import { isSafeBranch, run as sddAzure } from './sdd-azure.mjs'
import { readConfig } from './sdd-config.mjs'

/**
 * @typedef {'completed' | 'verified' | 'behind' | 'review' | 'refused' | 'timeout' | 'unverified' | 'failed'} State
 * @typedef {{ mode: 'find' | 'open' | 'merge', default: string, pr: string, source: string, title: string, descriptionFile: string, message: string, noMerge: boolean, bypassReviewers: boolean }} Options
 * @typedef {{ poll: number, merge: number, policies: number, complete: number, call: number }} Waits in seconds
 * @typedef {{ status: number | null, out: Buffer, err: string }} Result status is null after a signal
 * @typedef {{ command: string, args: string[], env: Record<string, string>, script?: string }} Launcher how to start az;
 *   with a script, it and its arguments go to the command's standard input, each ended by a NUL
 * @typedef {{ organization: string, project: string, repository: string }} Remote
 * @typedef {{ root: string, tmp: string, az: Launcher, remote: Remote, opts: Options }} Context
 * @typedef {{ status: number, out: string[], err: string[] }} Judged what a helper printed
 * @typedef {{ head: string, target: string, source: string, repositoryId: string, projectId: string }} Pr
 */

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const USAGE = `usage: sdd-azure-pr.sh find  --default <branch>
       sdd-azure-pr.sh open  --default <branch> --source <branch> --title <text>
                             --description-file <file>
       sdd-azure-pr.sh merge --default <branch> --pr <id> [--no-merge] [--bypass-reviewers]
                             [--message <text>]`
const PAGE = 1000
// Azure DevOps' resource id, for az rest's token.
const ADO_RESOURCE = '499b84ac-1321-427f-aa17-267ca6975798'
const DESCRIPTION_MAX = 4000
const SECS_MAX = 86400
const MS_PER_SECOND = 1000
const RM_RETRIES = 5
const GUID = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/
const FAILED_MERGES = ['rejectedByPolicy', 'failure', 'conflicts']
// Added to sdd-archive.mjs's exit status, so that node failing to run it (status 1) isn't read
// as its verdict.
const VERIFY_EXIT_BASE = 100
const VERIFY_STATUSES = [0, 1, 2, 3, 129, 130, 143]

// Reads a command and its arguments from standard input, and runs it. Git Bash, started by a program
// that isn't its own, puts a file's contents in place of an argument `@<file>`, and the names of
// files in place of one with a `*`. Nothing in standard input is changed.
// A shell script runs in this bash, not by `exec`: Git Bash's exec starts another process and ends
// this one, and then Windows no longer knows what to end with it (endAll).
const FROM_STDIN = 'unset SDD_AZ_START; args=(); while IFS= read -r -d "" x; do args+=("$x"); done; exec < /dev/null; ' +
  'IFS= read -r x < "${args[0]}"; x="${x%$\'\\r\'}"; case "$x" in "#!"*sh|"#!"*"sh "*) BASH_ARGV0="${args[0]}"; . "${args[@]}"; exit ;; esac; exec "${args[@]}"'

class UsageError extends Error {}
/** The run is over: its lines, then the state a merge ends in. */
class Ended extends Error {
  /** @param {State} state @param {string[]} [lines] */
  constructor(state, lines = []) {
    super(lines[0] ?? state)
    this.state = state
    this.lines = lines
  }
}

/** Set by the first signal that arrives. (A Ctrl+C in a terminal reaches verify too.) */
const stop = new AbortController()
/** The folder of notes shared with sdd-azure-pr.sh, which lists them; empty when run without it. */
const NOTES = process.env.SDD_AZURE_PR_NOTES ?? ''
/**
 * The pipe that sdd-azure-pr.sh holds the other end of, so the system closes that end when it
 * ends, however it ends. (A process id wouldn't do: it can be used again, and that of a killed
 * process stays in use until its parent has waited for it.) -1 on Windows, where the pipe is
 * standard input, and when run without that script.
 */
let launcherPipe = -1
/** Set once that end was seen closed. */
let launcherGone = false
/** How often a pause, or a call that a signal ends, looks for a reason to stop. */
const NOTE_CHECK_MS = 1000
/** How long a program that is ended has, before it is killed, and then to be gone. */
const KILL_AFTER_MS = 2000
const GONE_CHECK_MS = 50
const ON_WINDOWS = process.platform === 'win32'
/** The longest an az or git call may take, in seconds: SDD_AZ_WAIT_CALL. */
let callLimit = 300
/** What a request already sent may have done, for a run that then fails. */
let sent = ''
/** Whether a request was sent at all, or may have been. */
let requested = false

/** Leaves sdd-azure-pr.sh a note, for when this process is killed. @param {'sent' | 'ref'} name @param {string} text */
function note(name, text) {
  if (NOTES !== '') {
    writeFileSync(join(NOTES, name), text)
  }
}

/** Notes what the request about to be sent may do. @param {string} mayHave */
function noteSending(mayHave) {
  // The note first: if it can't be written, this throws, and nothing is sent.
  note('sent', mayHave)
  sent = mayHave
  requested = true
}

/** Notes what is known to have come of the request: nothing, when empty. @param {string} known */
function noteOutcome(known) {
  sent = ''
  try {
    note('sent', known)
  } catch {
    // The older note stays, and is only read if this process is killed: it says less, not more.
  }
}

// --- output ----------------------------------------------------------------------------------

/** False once a line couldn't be written. */
let written = true
/** @param {string} line */
const print = line => { written = writeLine(1, Buffer.from(line, 'utf8').toString('latin1')) && written }
/** @param {string} line */
const warn = line => { writeLine(2, Buffer.from(line, 'utf8').toString('latin1')) }
/** @param {string} line */
const say = line => print(`- ${line}`)
/** Output, each line quoted, so nothing in it starts a line of ours. @param {string} output */
const quoted = output => linesOf(output).map(x => `  | ${x}`)
/** The run failed, for this reason and what a program said about it. @param {string} reason @param {string} said */
const failure = (reason, said) => new Ended('failed', [`- ${reason}`, ...quoted(said)])

// --- the command line --------------------------------------------------------------------------

/** The options each mode takes; each may be given once. */
const OPTIONS = {
  find: ['--default'],
  open: ['--default', '--source', '--title', '--description-file'],
  merge: ['--default', '--pr', '--message', '--no-merge', '--bypass-reviewers'],
}
const FLAGS = ['--no-merge', '--bypass-reviewers']

/** @param {string} path */
function isFile(path) {
  try {
    return statSync(path).isFile()
  } catch {
    return false
  }
}

/**
 * @param {string[]} argv
 * @returns {Options}
 */
export function parse(argv) {
  const [mode, ...rest] = argv
  if (mode !== 'find' && mode !== 'open' && mode !== 'merge') {
    throw new UsageError(USAGE)
  }
  /** @type {Map<string, string>} */
  const given = new Map()
  for (let i = 0; i < rest.length; i++) {
    const option = rest[i]
    const isFlag = FLAGS.includes(option)
    if (!OPTIONS[mode].includes(option) || given.has(option) || (!isFlag && i + 1 >= rest.length)) {
      throw new UsageError(USAGE)
    }
    // A flag here means that the option's value was left out. Taken as the value, it would be lost,
    // and `--message --no-merge` would merge. Other text may start with dashes.
    if (!isFlag && FLAGS.includes(rest[i + 1])) {
      throw new UsageError(USAGE)
    }
    given.set(option, isFlag ? '' : rest[++i])
  }
  const value = (/** @type {string} */ x) => given.get(x) ?? ''
  const opts = {
    mode, default: value('--default'), pr: value('--pr'), source: value('--source'), title: value('--title'),
    descriptionFile: value('--description-file'), message: value('--message'),
    noMerge: given.has('--no-merge'), bypassReviewers: given.has('--bypass-reviewers'),
  }
  const complete = {
    find: () => true,
    open: () => opts.title !== '' && isFile(opts.descriptionFile) && isSafeBranch(opts.source),
    merge: () => /^[1-9][0-9]*$/.test(opts.pr),
  }
  if (!isSafeBranch(opts.default) || !complete[mode]()) {
    throw new UsageError(USAGE)
  }
  return opts
}

/**
 * The waits, each a whole number of seconds from the environment.
 * @param {Record<string, string | undefined>} env
 * @returns {Waits}
 */
export function waitsFrom(env) {
  const secs = (/** @type {string} */ name, /** @type {number} */ standard, /** @type {number} */ least) => {
    const value = env[name] || String(standard)
    if (!/^[0-9]{1,6}$/.test(value) || Number(value) < least || Number(value) > SECS_MAX) {
      throw new UsageError(`sdd-azure-pr: ${name} must be a whole number of seconds, at least ${least} and at most ${SECS_MAX}`)
    }
    return Number(value)
  }
  return {
    poll: secs('SDD_AZ_POLL', 10, 1),
    merge: secs('SDD_AZ_WAIT_MERGE', 120, 0),
    policies: secs('SDD_AZ_WAIT_POLICIES', 1200, 0),
    complete: secs('SDD_AZ_WAIT_COMPLETE', 120, 0),
    call: secs('SDD_AZ_WAIT_CALL', 300, 1),
  }
}

// --- child processes ---------------------------------------------------------------------------

function stopNoted() {
  try {
    return NOTES !== '' && statSync(join(NOTES, 'signal')).size > 0
  } catch {
    return false
  }
}

/** Starts watching sdd-azure-pr.sh's pipe. @param {string} pipe its path, or `stdin` */
function watchLauncher(pipe) {
  if (pipe !== 'stdin') {
    launcherPipe = openSync(pipe, constants.O_RDONLY | constants.O_NONBLOCK)
    return
  }
  const gone = () => { launcherGone = true }
  process.stdin.on('end', gone).on('close', gone).on('error', gone).resume()
  // It must not keep this process running. (Not every kind of standard input can.)
  if ('unref' in process.stdin) {
    process.stdin.unref()
  }
}

/** Was sdd-azure-pr.sh killed? */
function launcherKilled() {
  // Read, not waited for: macOS doesn't tell Node that a named pipe was closed.
  if (launcherPipe !== -1 && !launcherGone) {
    try {
      launcherGone = readSync(launcherPipe, Buffer.alloc(1)) === 0
    } catch (error) {
      // EAGAIN: it is still open.
      launcherGone = /** @type {NodeJS.ErrnoException} */ (error).code !== 'EAGAIN'
    }
  }
  return launcherGone
}

/** Why the run has to stop now, or empty. */
function reasonToStop() {
  if (stop.signal.aborted || stopNoted()) {
    return '- stopped by a signal'
  }
  return launcherKilled() ? '- stopped, since sdd-azure-pr.sh was killed: run it again' : ''
}

function stopIfAsked() {
  const reason = reasonToStop()
  if (reason !== '') {
    throw new Ended('failed', [reason])
  }
}

/** Waits, unless something asks the run to stop. @param {number} ms */
async function pause(ms) {
  const end = performance.now() + ms
  for (let left = ms; left > 0; left = end - performance.now()) {
    await delay(Math.min(left, NOTE_CHECK_MS), undefined, { signal: stop.signal }).catch(() => {})
    stopIfAsked()
  }
}

/** A program that couldn't be started, so it did nothing. */
class NotStarted extends Ended {}

/** Sends a signal to a process, or to a process group (its id, negative); 0 only asks. Is anything of it left? @param {number} id @param {NodeJS.Signals | 0} signal */
function sendTo(id, signal) {
  try {
    process.kill(id, signal)
    return true
  } catch (error) {
    // ESRCH: nothing is left of it. Another error: something is, that can't be reached.
    return /** @type {NodeJS.ErrnoException} */ (error).code !== 'ESRCH'
  }
}

/**
 * Ends a program and what it started: az is often a script that starts the Python that sends the
 * request, and git on Windows a small program that starts the real one.
 * @param {number} id
 * @returns {Promise<boolean>} is all of it gone?
 */
async function endAll(id) {
  if (ON_WINDOWS) {
    const taskkill = win32.join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'taskkill.exe')
    // Its status doesn't tell: it also fails for a process that ended because another one had.
    spawnSync(taskkill, ['/PID', String(id), '/T', '/F'], { stdio: 'ignore', windowsHide: true, timeout: KILL_AFTER_MS * RM_RETRIES })
  }
  // On Windows there are no groups, and taskkill has done the ending.
  const target = ON_WINDOWS ? id : -id
  for (const signal of /** @type {const} */ (ON_WINDOWS ? [0] : ['SIGTERM', 'SIGKILL'])) {
    sendTo(target, signal)
    const end = performance.now() + KILL_AFTER_MS
    while (performance.now() < end) {
      if (!sendTo(target, 0)) {
        return true
      }
      await delay(GONE_CHECK_MS)
    }
  }
  return false
}

/**
 * Runs a program, and returns what it printed. It is ended, and the run with it, when it takes
 * longer than an az or git call may, or when something asks the run to stop.
 * @param {string} command
 * @param {string[]} args
 * @param {{ env?: Record<string, string>, log?: string, input?: string, ends?: 'asked' | 'late' | 'never' }} [options] log: a file for both its streams, in the order they were written; input: its standard input;
 *   ends: 'late' when only the limit ends it, 'never' when nothing does
 * @returns {Promise<Result>}
 */
async function spawned(command, args, { env = {}, log, input, ends = 'asked' } = {}) {
  const fd = log === undefined ? null : openSync(log, 'w')
  try {
    return await new Promise((done, reject) => {
      /** @type {Buffer[]} */
      const out = []
      /** @type {Buffer[]} */
      const err = []
      const failed = (/** @type {unknown} */ error) => reject(new NotStarted('failed', [`- cannot run ${command}: ${messageOf(error)}`]))
      let child
      let ending = false
      try {
        // In a process group of its own, so that all of it can be ended.
        child = spawn(command, args, { env: { ...process.env, ...env }, stdio: [input === undefined ? 'ignore' : 'pipe', fd ?? 'pipe', fd ?? 'pipe'], windowsHide: true, detached: ends !== 'never' && !ON_WINDOWS })
      } catch (error) {
        // Node throws some errors here, and gives the others to the listener below.
        failed(error)
        return
      }
      // One that ends without reading it all fails by its status.
      child.stdin?.on('error', () => {}).end(input)
      child.stdout?.on('data', x => { out.push(x) })
      child.stderr?.on('data', x => { err.push(x) })
      const started = performance.now()
      const stopFor = async (/** @type {string} */ reason) => {
        ending = true
        clearInterval(watch)
        const gone = await endAll(/** @type {number} */ (child.pid))
        // Not waited for: what couldn't be ended can hold its output open.
        for (const x of [child.stdin, child.stdout, child.stderr]) {
          x?.destroy()
        }
        child.unref()
        reject(new Ended('failed', gone ? [reason] : [reason, `- ${name} could not be stopped, and may still be running`]))
      }
      const name = basename(command)
      const watch = ends === 'never' ? undefined : setInterval(() => {
        if (performance.now() - started >= callLimit * MS_PER_SECOND) {
          void stopFor(`- ${name} was still running after ${callLimit}s (SDD_AZ_WAIT_CALL), so it was ended`)
          return
        }
        const reason = ends === 'asked' ? reasonToStop() : ''
        if (reason !== '') {
          void stopFor(reason)
        }
      }, NOTE_CHECK_MS)
      child.on('error', error => {
        clearInterval(watch)
        // Only one that never ran did nothing.
        if (child.pid === undefined) {
          failed(error)
        }
      })
      child.on('close', (status, signal) => {
        clearInterval(watch)
        if (ending) {
          return
        }
        const why = signal === null ? '' : `stopped by ${signal}\n`
        done({ status, out: Buffer.concat(out), err: Buffer.concat(err).toString('utf8') + why })
      })
    })
  } finally {
    if (fd !== null) {
      closeSync(fd)
    }
  }
}

/** @param {Parameters<typeof spawned>} args */
async function run(...args) {
  stopIfAsked()
  const result = await spawned(...args)
  stopIfAsked()
  return result
}

/** @param {string} root @param {string[]} args */
const git = (root, args) => run('git', ['-C', root, ...args])
/** Output that is one line. @param {Result} result */
const lineOf = result => result.out.toString('utf8').replace(/[\r\n]+$/, '')

/**
 * How to start az, or null when it isn't installed. Throws when it is, but can't be started, or
 * is only in the repository. On Windows, az is a batch file and a bash script. Node can't run the
 * first without cmd.exe, which would read `%` and `&` in a project's name as its own, so this does
 * what both do: start the python.exe that the installer puts in the folder above them. Another
 * kind of install (pip's, say) has the bash script, which Git Bash runs. An az.exe is started as
 * it is.
 * `-X utf8` is this script's own: `-I` makes Python ignore PYTHONIOENCODING.
 * @param {{ platform: string, env: Record<string, string | undefined>, exists: (file: string) => boolean, repo: string, real: (file: string) => string }} options
 *   exists: is this a file that can be run? repo, real: findBash's; neither az nor bash is ever run from the repository or a node_modules/.bin, nor through a link into the repository
 * @returns {Launcher | null}
 */
export function findAz({ platform, env, exists, repo, real }) {
  const key = Object.keys(env).find(x => (platform === 'win32' ? x.toUpperCase() : x) === 'PATH')
  const path = key === undefined ? '' : env[key] ?? ''
  const paths = platform === 'win32' ? win32 : posix
  const ours = (/** @type {string} */ x) => /[\\/]node_modules[\\/]\.bin[\\/]?$/i.test(paths.normalize(x)) || isInside(x, repo, paths) || isInside(real(x), repo, paths)
  // Absolute entries only, as in bash.mjs: never an az committed in the current folder.
  const all = path.split(paths.delimiter).map(x => (platform === 'win32' ? x.trim().replace(/^"(.*)"$/, '$1') : x)).filter(x => paths.isAbsolute(x))
  const dirs = all.filter(x => !ours(x))
  const planted = all.flatMap(x => ['az', 'az.cmd', 'az.exe'].map(y => paths.join(x, y)).filter(y => exists(y) && (ours(x) || ours(y))))[0]
  const usable = (/** @type {string} */ x) => exists(x) && !ours(x)
  const none = () => {
    if (planted !== undefined) {
      throw new Ended('failed', [`- the only az on PATH is ${planted}, and one in the repository or in a node_modules/.bin is never run: install the Azure CLI (https://aka.ms/azcli), then run again`])
    }
    return null
  }
  if (platform !== 'win32') {
    const az = dirs.map(x => posix.join(x, 'az')).find(usable)
    return az === undefined ? none() : { command: az, args: [], env: {} }
  }
  let unusable = ''
  for (const dir of dirs) {
    const exe = win32.join(dir, 'az.exe')
    if (usable(exe)) {
      return { command: exe, args: [], env: {} }
    }
    const python = win32.join(dir, '..', 'python.exe')
    if (usable(win32.join(dir, 'az.cmd')) && usable(python)) {
      return { command: python, args: ['-X', 'utf8', '-IBm', 'azure.cli'], env: { AZ_INSTALLER: 'MSI' } }
    }
    const script = win32.join(dir, 'az')
    const bash = usable(script) ? findBash({ platform, env, exists, repo, real }) : null
    if (bash !== null) {
      // The script starts a Windows program: Git Bash must not rewrite an argument as a path.
      return {
        command: bash, args: ['-c', 'eval "$SDD_AZ_START"'], script: script.replaceAll('\\', '/'),
        env: { MSYS2_ARG_CONV_EXCL: '*', SDD_AZ_START: FROM_STDIN },
      }
    }
    unusable ||= [script, win32.join(dir, 'az.cmd')].find(usable) ?? ''
  }
  if (unusable !== '') {
    throw new Ended('failed', [`- az is installed (${unusable}), but can't be started from here: that takes the python.exe Azure CLI's installer puts in the folder above it, or az's bash script and Git Bash (install Git for Windows, or name its bash.exe in SDD_BASH)`])
  }
  return none()
}

/** @param {string} file */
function canRun(file) {
  try {
    accessSync(file, constants.X_OK)
    return statSync(file).isFile()
  } catch {
    return false
  }
}

/**
 * az, with JSON output in UTF-8: on Windows it otherwise writes in the system's code page, which
 * mangles or drops a non-ASCII name. (The installer's python.exe takes findAz's option instead.)
 * @param {Launcher} az
 * @param {string[]} args
 * @param {typeof spawned} [how]
 */
function azJson(az, args, how = run) {
  const env = { ...az.env, PYTHONIOENCODING: 'utf-8' }
  const all = [...args, '-o', 'json']
  return az.script === undefined
    ? how(az.command, [...az.args, ...all], { env })
    : how(az.command, az.args, { env, input: [az.script, ...all].map(x => `${x}\0`).join('') })
}

/**
 * An az call whose output goes to a file, for the helpers. Ends the run when it fails.
 * @param {Context} ctx
 * @param {string} what the call, for the message
 * @param {string} file its name in the scratch folder
 * @param {string[]} args
 * @returns {Promise<string>} the file's path
 */
async function fetched({ az, tmp }, what, file, args) {
  const { status, out, err } = await azJson(az, args)
  if (status !== 0) {
    throw failure(`${what} failed:`, err)
  }
  const path = join(tmp, file)
  writeFileSync(path, out)
  return path
}

/**
 * An Azure DevOps REST call through az rest, with a JSON body. What it may do is noted right before
 * az starts, until it is known to have done nothing.
 * @param {Context} ctx
 * @param {string} mayHave
 * @param {string} method
 * @param {string} url
 * @param {string} body
 */
async function azRest({ az, tmp }, mayHave, method, url, body) {
  const file = join(tmp, 'request.json')
  writeFileSync(file, body)
  /** @type {typeof spawned} */
  const sending = async (command, args, options) => {
    stopIfAsked()
    noteSending(mayHave)
    try {
      return await spawned(command, args, { ...options, ends: 'late' })
    } catch (error) {
      if (error instanceof NotStarted) {
        noteOutcome('')
        requested = false
      }
      throw error
    }
  }
  const result = await azJson(az, ['rest', '--method', method, '--resource', ADO_RESOURCE, '--url', url,
    '--headers', 'Content-Type=application/json', '--body', `@${file}`], sending)
  const refused = result.status !== 0 && isRefusal(result.err)
  const unsent = result.status !== 0 && isSignedOut(result.err)
  if (refused || unsent) {
    noteOutcome('')
    requested = refused
  } else {
    // Not before: a refusal is known, whatever arrived meanwhile.
    stopIfAsked()
  }
  return { ...result, refused }
}

// How az rest names the HTTP statuses that mean the request was refused, before the answer's body.
const REFUSED = /^ERROR: (Bad Request|Unauthorized|Forbidden|Not Found|Method Not Allowed|Conflict|Gone|Precondition Failed|Unsupported Media Type|Unprocessable Entity)\(\{/im
/**
 * Did Azure DevOps itself refuse the request? It then did nothing. After any other failure (the
 * connection lost, a timeout, a server error, a proxy's answer) it may have done what was asked.
 * @param {string} said az's error output
 */
export const isRefusal = said => REFUSED.test(said) && /\bTF\d{5,}\b|"typeKey":/.test(said)

/**
 * Did az stop because it has no token? It gets one before it sends anything.
 * @param {string} said az's error output
 */
export const isSignedOut = said => /^ERROR: (Please run 'az login'|AADSTS\d+:|User '.*' does not exist in MSAL token cache|Can't find token from MSAL cache)/m.test(said)

/** @param {string} file @returns {any} */
function jsonIn(file) {
  // az on Windows can write a UTF-8 byte order mark first.
  return JSON.parse(readFileSync(file, 'utf8').replace(/^\ufeff/, ''))
}

/**
 * One of sdd-azure.mjs's commands, in this process.
 * @param {string[]} args
 * @param {string} [cwd]
 * @returns {Judged}
 */
function helper(args, cwd) {
  /** @type {string[]} */
  const out = []
  /** @type {string[]} */
  const err = []
  const status = sddAzure(args, { out: x => { out.push(x) }, err: x => { err.push(x) }, stdin: () => '', cwd })
  return { status, out, err }
}

/** @param {string} command @param {Judged} judged */
const helperFailure = (command, { err }) => failure(`sdd-azure.mjs ${command} failed:`, err.join('\n'))
/** A helper's lines without its `<key>=` ones. @param {Judged} judged @param {string} key */
const linesWithout = ({ out }, key) => out.filter(x => !x.startsWith(`${key}=`))
/** @param {Judged} judged @param {string} key */
const valueOf = ({ out }, key) => out.find(x => x.startsWith(`${key}=`))?.slice(key.length + 1) ?? ''

// --- what every mode needs ---------------------------------------------------------------------

/**
 * @param {Options} opts
 * @param {string} tmp
 * @returns {Promise<Context>}
 */
async function prepare(opts, tmp) {
  const top = await git(SCRIPT_DIR, ['rev-parse', '--show-toplevel'])
  if (top.status !== 0) {
    throw failure('cannot find this checkout\'s top folder:', top.err)
  }
  const root = lineOf(top)
  const az = findAz({ platform: process.platform, env: process.env, exists: canRun, repo: realPath(root), real: realPath })
  if (az === null) {
    throw new Ended('failed', ['- az is not installed: install the Azure CLI (https://aka.ms/azcli), run `az extension add --name azure-devops` and `az login`, then run again'])
  }
  // Only a warning: az can install an extension on first use (extension.use_dynamic_install).
  if ((await azJson(az, ['extension', 'show', '--name', 'azure-devops'])).status !== 0) {
    say('warning: az\'s azure-devops extension is not installed; if an az call below fails, run `az extension add --name azure-devops` and run again')
  }
  const origin = helper(['remote'], root)
  if (origin.status !== 0) {
    throw origin.out.length > 0 ? new Ended('failed', origin.out) : helperFailure('remote', origin)
  }
  return { root, tmp, az, remote: JSON.parse(origin.out[0]), opts }
}

/** The repository's REST URL, with a path and query after it. @param {Remote} remote @param {{ repositoryId: string, projectId: string }} ids @param {string} rest */
const repoUrl = (remote, ids, rest) => `${remote.organization}/${ids.projectId}/_apis/git/repositories/${ids.repositoryId}/${rest}`

// --- find and open -----------------------------------------------------------------------------

/** @param {Context} ctx */
async function find(ctx) {
  const { organization, project, repository } = ctx.remote
  const list = (/** @type {string} */ file, /** @type {string[]} */ ...page) => fetched(ctx, 'az repos pr list', file, [
    'repos', 'pr', 'list', '--org', organization, '--project', project, '--repository', repository,
    '--status', 'active', '--target-branch', ctx.opts.default, ...page])
  const first = await list('list.json', '--top', String(PAGE))
  // In case Azure DevOps returns fewer than --top: the list past this page must be empty. (A
  // full page is refused by find-archive anyway.)
  let count = 0
  try {
    count = jsonIn(first)?.length ?? 0
  } catch {
    // find-archive says what is wrong with it.
  }
  const after = count > 0 && count < PAGE ? ['--after', await list('more.json', '--skip', String(count), '--top', String(PAGE))] : []
  const found = helper(['find-archive', '--page-size', String(PAGE), ...after, first])
  if (found.status !== 0) {
    throw helperFailure('find-archive', found)
  }
  found.out.forEach(print)
}

/** @param {Context} ctx */
async function open(ctx) {
  const { remote, opts } = ctx
  const repo = jsonIn(await fetched(ctx, 'az repos show', 'repo.json',
    ['repos', 'show', '--org', remote.organization, '--project', remote.project, '--repository', remote.repository]))
  const ids = { repositoryId: String(repo?.id), projectId: String(repo?.project?.id) }
  if (!GUID.test(ids.repositoryId) || !GUID.test(ids.projectId)) {
    throw new Ended('failed', ['- az repos show printed no repository or project id (a GUID)'])
  }
  const description = readFileSync(opts.descriptionFile, 'utf8')
  if (description.length > DESCRIPTION_MAX) {
    throw new Ended('failed', [`- the description is ${description.length} characters; Azure DevOps takes at most ${DESCRIPTION_MAX}`])
  }
  // A JSON body, so the description reaches Azure DevOps as written, newlines and all.
  const body = { sourceRefName: `refs/heads/${opts.source}`, targetRefName: `refs/heads/${opts.default}`, title: opts.title, description }
  const created = await azRest(ctx, 'the PR may have been opened: run `find` before opening it again', 'post', repoUrl(remote, ids, 'pullrequests?api-version=7.1'), JSON.stringify(body))
  if (created.status !== 0) {
    throw failure('creating the PR failed:', created.err)
  }
  const file = join(ctx.tmp, 'created.json')
  writeFileSync(file, created.out)
  const id = String(jsonIn(file)?.pullRequestId)
  if (!/^[1-9][0-9]*$/.test(id)) {
    throw new Ended('failed', ['- Azure DevOps returned no PR id'])
  }
  print(`pr=${id}`)
}

// --- merge -------------------------------------------------------------------------------------

/**
 * Reads the PR and checks it with `sdd-azure.mjs pr`: null while its merge is being computed.
 * Ends the run when it can't be read or adopted.
 * @param {Context} ctx
 * @returns {Promise<Pr | null>}
 */
async function readPr(ctx) {
  const { remote, opts } = ctx
  const file = await fetched(ctx, 'az repos pr show', 'pr.json', ['repos', 'pr', 'show', '--org', remote.organization, '--id', opts.pr])
  const judged = helper(['pr', '--default', opts.default, '--project', remote.project, '--repository', remote.repository, file])
  switch (judged.status) {
    case 0:
      return {
        head: valueOf(judged, 'head'), target: valueOf(judged, 'target'), source: valueOf(judged, 'source'),
        repositoryId: valueOf(judged, 'repository_id'), projectId: valueOf(judged, 'project_id'),
      }
    case 1:
      throw new Ended('refused', linesWithout(judged, 'pr'))
    case 4:
      return null
    default:
      throw helperFailure('pr', judged)
  }
}

/**
 * Reads the policy evaluations and judges them.
 * @param {Context} ctx
 * @returns {Promise<{ state: string, unmet: string[] }>}
 */
async function readPolicies(ctx) {
  const file = await fetched(ctx, 'az repos pr policy list', 'policies.json',
    ['repos', 'pr', 'policy', 'list', '--org', ctx.remote.organization, '--id', ctx.opts.pr, '--top', String(PAGE)])
  const judged = helper(['policies', '--page-size', String(PAGE), file])
  const state = valueOf(judged, 'policies')
  // Anything else is bad input, or a page too full to be complete.
  if (judged.status > 1 || state === '') {
    throw helperFailure('policies', judged)
  }
  return { state, unmet: linesWithout(judged, 'policies') }
}

/**
 * The commit a ref names on origin, by its exact name (ls-remote matches by the name's tail, so
 * refs/heads/x/<ref> would match too); empty when it is gone.
 * @param {Context} ctx
 * @param {string} ref
 * @param {string} name for the message
 */
async function remoteSha({ root }, ref, name) {
  const listed = await git(root, ['ls-remote', 'origin', ref])
  if (listed.status !== 0) {
    throw failure(`cannot read origin's ${name}:`, listed.err)
  }
  return linesOf(listed.out.toString('utf8')).map(x => x.split('\t')).find(x => x[1] === ref)?.[0] ?? ''
}

/** The default branch's tip on origin. @param {Context} ctx */
const tipOf = ctx => remoteSha(ctx, `refs/heads/${ctx.opts.default}`, ctx.opts.default)

/**
 * Step 1: a clean checkout of the default branch's tip, with what the tip's lock pins installed.
 * @param {Context} ctx
 * @returns {Promise<string>} the tip
 */
async function checkCheckout(ctx) {
  const { root, tmp, opts } = ctx
  const tip = await tipOf(ctx)
  if (tip === '') {
    throw new Ended('failed', [`- origin has no branch ${opts.default}`])
  }
  const head = await git(root, ['rev-list', '-1', '--end-of-options', 'HEAD'])
  if (head.status !== 0) {
    throw failure('cannot read this checkout\'s commit:', head.err)
  }
  const changes = await git(root, ['status', '--porcelain'])
  if (changes.status !== 0) {
    throw failure('cannot tell whether this checkout is clean (git status failed):', changes.err)
  }
  if (lineOf(head) !== tip || changes.out.length > 0) {
    throw new Ended('failed', [`- run this from a clean checkout of ${opts.default}'s tip (${tip}): its scripts and settings judge the PR`])
  }
  // node_modules is ignored, so a clean checkout can still hold what a PR branch's `npm ci`
  // installed: the CLI that verifies must be the one the tip's lock file pins. The lock is read
  // from the tip's commit, not the working tree, which an ignored or skip-worktree file escapes.
  // npm ci prefers npm-shrinkwrap.json, so this does too.
  let name = ''
  for (const x of ['npm-shrinkwrap.json', 'package-lock.json']) {
    if (name === '' && (await git(root, ['cat-file', '-e', '--end-of-options', `${tip}:${x}`])).status === 0) {
      name = x
    }
  }
  if (name === '') {
    throw new Ended('failed', [`- ${opts.default} has no package-lock.json, so nothing pins the OpenSpec CLI that would verify: create one with \`npm install --package-lock-only --ignore-scripts\` (npm 7 or later; it installs nothing and runs no scripts), commit it, and run again`])
  }
  const lock = await git(root, ['show', '--end-of-options', `${tip}:${name}`])
  if (lock.status !== 0) {
    throw failure(`cannot read ${opts.default}'s ${name}:`, lock.err)
  }
  const lockFile = join(tmp, 'lock.json')
  writeFileSync(lockFile, lock.out)
  const installed = helper(['installed', '--lock', lockFile, root])
  if (installed.status === 1) {
    throw new Ended('failed', [...linesWithout(installed, 'installed'),
      `- node_modules was not installed from ${opts.default}'s ${name}, so the OpenSpec CLI that would verify isn't the pinned one: install from ${opts.default}'s lock (reviewed when it merged) with \`npm ci --ignore-scripts --include=dev\` in this clean checkout of its tip, then run again (if the lock itself pins no OpenSpec, fix and commit the lock first)`])
  }
  if (installed.status !== 0) {
    throw new Ended('failed', [...helperFailure('installed', installed).lines,
      `- a lock file or install record without \`packages\` comes from npm 6 or lockfileVersion 1: the owner regenerates ${name} with npm 7 or later on a branch and merges it; then install from it with \`npm ci --ignore-scripts --include=dev\` in this clean checkout of ${opts.default}'s tip`])
  }
  return tip
}

/**
 * Tries until it gets a result, with a pause of `poll` seconds between tries. The last try starts
 * within `most` seconds, or one pause after them.
 * @template T
 * @param {number} most
 * @param {number} poll
 * @param {() => Promise<{ done: T } | { timeout: string[] }>} attempt timeout: the lines to end with
 * @returns {Promise<T>}
 */
export async function until(most, poll, attempt) {
  const start = performance.now()
  for (;;) {
    const result = await attempt()
    if ('done' in result) {
      return result.done
    }
    if (performance.now() - start >= most * MS_PER_SECOND) {
      throw new Ended('timeout', result.timeout)
    }
    await pause(poll * MS_PER_SECOND)
  }
}

/**
 * Step 2: the PR, once its merge is computed and its head is its branch's, which is fetched.
 * @param {Context} ctx
 * @param {Waits} waits
 * @param {string} tip
 * @param {string} ref where the head is fetched into
 * @returns {Promise<Pr>}
 */
function settledPr(ctx, waits, tip, ref) {
  const { root, opts } = ctx
  const waiting = (/** @type {string} */ x) => ({ timeout: [`- still waiting for ${x} after ${waits.merge}s`] })
  return until(waits.merge, waits.poll, async () => {
    const pr = await readPr(ctx)
    if (pr === null) {
      return waiting('the PR\'s merge to be computed')
    }
    const got = await git(root, ['fetch', '-q', '--no-tags', 'origin', `+${pr.source}:${ref}`])
    if (got.status !== 0) {
      throw failure(`cannot fetch ${pr.source}:`, got.err)
    }
    const parsed = await git(root, ['rev-parse', '--verify', '--end-of-options', ref])
    if (parsed.status !== 0) {
      throw failure('cannot read the fetched head:', parsed.err)
    }
    if (lineOf(parsed) !== pr.head) {
      // Azure DevOps updates the PR's head a little after a push: read it again.
      return waiting(`the PR to name its branch's head (${lineOf(parsed)}; it says ${pr.head})`)
    }
    if (pr.target !== tip) {
      // It recomputes the merge after a push to the PR, but not when only the default branch
      // moved: waiting for a PR that is behind would never end.
      await checkBased(ctx, tip, pr.head)
      return waiting(`Azure DevOps to compute the PR's merge against ${opts.default}'s tip ${tip} (it says ${pr.target}; if it never does, ${opts.default} moved, or origin is a mirror that lags Azure DevOps)`)
    }
    return { done: pr }
  })
}

/**
 * Step 3: is the PR's head based on the tip?
 * @param {Context} ctx
 * @param {string} tip
 * @param {string} head
 */
async function checkBased({ root, opts }, tip, head) {
  // It exits 1 for "no"; anything else (128) is git failing, not a branch behind.
  const based = await git(root, ['merge-base', '--is-ancestor', '--end-of-options', tip, head])
  if (based.status === 1) {
    throw new Ended('behind', [`- the PR's branch is behind ${opts.default} (${tip}): merge ${opts.default} into it, push, and run again. If ${opts.default} only takes a rebase, make the archive again on a new branch from its tip instead: a merge commit would be refused`])
  }
  if (based.status !== 0) {
    throw failure(`cannot tell whether the PR's head is based on ${opts.default}'s tip (git merge-base exited ${based.status}):`, based.err)
  }
}

/**
 * Did verify pass, for exactly these commits? The verdict is the last line that isn't empty, right
 * after the comparison, and the exit status says the same: a success line from a run that exited 1
 * isn't one, and exit 0 also means not-an-archive-pr.
 * @param {number} status
 * @param {string} output
 * @param {string} tip
 * @param {string} head
 */
export function verifyPassed(status, output, tip, head) {
  const last = output.split('\n').filter(x => /[^ \t]/.test(x)).slice(-2)
  return status === 0 && last.length === 2 && last[0] === `- compared base ${tip} with result ${head}` && last[1] === 'archive-mechanical: success'
}

/**
 * Step 4, the gate: verify, with this checkout's scripts, in a process of its own. Nothing here
 * ends it: it ends each of its steps after 10 minutes, and removes its temporary checkout.
 * @param {Context} ctx
 * @param {string} tip
 * @param {string} head
 */
async function verify({ root, tmp, opts }, tip, head) {
  const log = join(tmp, 'verify.log')
  const ran = await run(process.execPath, [join(SCRIPT_DIR, 'sdd-archive.mjs'), 'verify', '-C', root, '--base', tip, '--result', head],
    { log, env: { SDD_ARCHIVE_EXIT_BASE: String(VERIFY_EXIT_BASE) }, ends: 'never' })
  // Bytes, one character each: file names in it may not be UTF-8.
  const output = readFileSync(log, 'latin1').replace(/\n+$/, '')
  written = writeLine(1, output) && written
  const status = (ran.status ?? -1) - VERIFY_EXIT_BASE
  // 2 or more is verify unable to run (a usage error, OpenSpec not installed, git failing), and a
  // status that isn't its own is node unable to run it. Neither is a verdict on the PR.
  if (status >= 2 || !VERIFY_STATUSES.includes(status)) {
    const how = VERIFY_STATUSES.includes(status) ? `sdd-archive.mjs exited ${status}` : `node ended with ${ran.status ?? 'a signal'} before it finished`
    throw new Ended('failed', [`- verify could not run (${how}): fix what the lines above say, usually in this checkout, and run again`])
  }
  if (!verifyPassed(status, output, tip, head)) {
    throw new Ended('refused', [`- verify did not pass: this is not a mechanical archive of ${opts.default}, or ${opts.default} can't be archived as it is. Report the lines above and leave the PR to its owner`])
  }
}

/**
 * Step 6: the policies, once no build is still running, let the PR complete.
 * @param {Context} ctx
 * @param {Waits} waits
 */
async function checkPolicies(ctx, waits) {
  const { state, unmet } = await until(waits.policies, waits.poll, async () => {
    const read = await readPolicies(ctx)
    return read.state !== 'pending' ? { done: read }
      : { timeout: [...read.unmet, `- a build was still queued or running after ${waits.policies}s: a manual or expired build needs queueing`] }
  })
  if (state === 'blocked') {
    throw new Ended('refused', [...unmet, '- a blocking policy isn\'t met, and waiting won\'t meet it'])
  }
  if (state === 'approval') {
    throw new Ended('review', [...unmet, '- the PR needs an approval from the reviewers its Required reviewers policy names (a group: any member\'s approval): run again once it has one; --bypass-reviewers never skips this policy'])
  }
  if (state === 'reviewers' && !ctx.opts.bypassReviewers) {
    throw new Ended('review', [...unmet, '- the PR needs an approval: run again once it has one'])
  }
}

/**
 * Step 7: reads everything again, right before completing, and builds the completion's body.
 * @param {Context} ctx
 * @param {Pr} verified the PR as it was verified; a later read never replaces its commit
 * @param {string} tip
 * @returns {Promise<{ url: string, body: string }>}
 */
async function completion(ctx, verified, tip) {
  const { remote, opts, tmp } = ctx
  // At the same time: each az call takes seconds to start on Windows, and what they read has to be
  // as fresh as it can be. All of them end before the first failure, in this order, is reported.
  // Each may rewrite the azure-devops extension's cache of the REST API's routes under
  // ~/.azure-devops, which has no lock; the extension fetches one it can't read again.
  const reads = await Promise.allSettled([
    readPr(ctx),
    readPolicies(ctx),
    fetched(ctx, 'az repos policy list', 'merge-policies.json', ['repos', 'policy', 'list', '--org', remote.organization,
      '--project', verified.projectId, '--repository-id', verified.repositoryId, '--branch', opts.default]),
  ])
  const [prRead, policiesRead, mergePoliciesRead] = reads
  if (prRead.status === 'rejected') {
    throw prRead.reason
  }
  const pr = prRead.value
  if (pr === null) {
    throw new Ended('behind', [`- the PR's merge is being recomputed (someone pushed to it, say): run again`])
  }
  if (policiesRead.status === 'rejected') {
    throw policiesRead.reason
  }
  if (policiesRead.value.state === 'pending') {
    throw new Ended('timeout', [...policiesRead.value.unmet, '- a build was queued again right before completing: run again once it finishes'])
  }
  if (mergePoliciesRead.status === 'rejected') {
    throw mergePoliciesRead.reason
  }
  // After them, so a push while they ran is seen.
  const now = await tipOf(ctx)
  if (now !== tip) {
    throw new Ended('behind', [`- ${opts.default} moved since the verify (${tip}, now ${now || 'gone'}): run again`])
  }
  // The PR's branch, read from git too: Azure DevOps names a push as the PR's head a little after
  // it lands, so a push since the verify can still read as the verified head above. Only as fresh
  // as origin: where origin is a mirror that lags Azure DevOps, a push it hasn't copied yet still
  // reads as the verified head, and only the API's pin on the source commit stands in the way.
  const source = await remoteSha(ctx, pr.source, pr.source)
  if (source !== verified.head) {
    throw new Ended('refused', [`- the PR's branch ${pr.source} is ${source || 'gone'} on origin, not the verified ${verified.head}: someone pushed after it was verified. Leave the PR to its owner`])
  }
  // Azure DevOps' own view of the target: the commit it computed the PR's merge against, which
  // the completion merges onto. The tip check above reads origin, which can be a mirror (an
  // insteadOf rewrite) that lags; this reads Azure DevOps.
  if (pr.target !== tip) {
    throw new Ended('behind', [`- Azure DevOps computed the PR's merge against ${pr.target}, not the verified ${tip}: ${opts.default} moved, or Azure DevOps hasn't recomputed the merge yet. Run again (if it keeps saying this while origin's ${opts.default} is ${tip}, origin is a mirror that lags Azure DevOps: wait for it, or point origin at Azure DevOps)`])
  }
  // complete-body checks the target again, as it checks the head: the body is never built for
  // another one.
  const built = helper(['complete-body', '--commit', verified.head, '--target', tip, '--pr', join(tmp, 'pr.json'),
    '--policies', join(tmp, 'policies.json'), '--merge-policies', mergePoliciesRead.value,
    ...(opts.message === '' ? [] : ['--message', opts.message]), ...(opts.bypassReviewers ? ['--bypass-reviewers'] : [])])
  if (built.status === 1) {
    throw new Ended('refused', built.out)
  }
  if (built.status !== 0) {
    throw helperFailure('complete-body', built)
  }
  const body = built.out.join('\n')
  await checkReplay(ctx, JSON.parse(body).completionOptions.mergeStrategy, tip, verified.head)
  return { url: repoUrl(remote, pr, `pullrequests/${opts.pr}?api-version=7.1`), body }
}

/**
 * Does the strategy land the tree that was verified? A squash or a merge does. A rebase replays the
 * branch's commits, without its merge commits: what only a merge commit changed (a file it
 * removed, say) lands otherwise than in the verified head.
 * @param {Context} ctx
 * @param {string} strategy
 * @param {string} tip
 * @param {string} head
 */
async function checkReplay({ root, opts }, strategy, tip, head) {
  if (strategy === 'squash' || strategy === 'noFastForward') {
    return
  }
  const merges = await git(root, ['rev-list', '--min-parents=2', '-1', '--end-of-options', `${tip}..${head}`])
  if (merges.status !== 0) {
    throw failure('cannot tell whether the PR\'s branch has a merge commit:', merges.err)
  }
  if (lineOf(merges) !== '') {
    throw new Ended('refused', [`- ${opts.default} only takes a rebase, and the PR's branch has a merge commit (${lineOf(merges)}), which a rebase drops: what lands could differ from what was verified. Abandon this PR and make the archive again on a new branch from ${opts.default}'s tip, or allow squash in the merge strategy policy`])
  }
}

/**
 * Step 8, after the PATCH: waits for the completion, and confirms what landed.
 * @param {Context} ctx
 * @param {Waits} waits
 * @param {string} tip
 * @param {string} head
 * @param {string} strategy
 * @returns {Promise<State>}
 */
async function confirm(ctx, waits, tip, head, strategy) {
  const landed = await until(waits.complete, waits.poll, async () => {
    const pr = jsonIn(await fetched(ctx, 'az repos pr show', 'done.json', ['repos', 'pr', 'show', '--org', ctx.remote.organization, '--id', ctx.opts.pr]))
    if (pr?.status === 'completed') {
      return { done: pr }
    }
    if (pr?.status === 'abandoned') {
      throw new Ended('refused', ['- the PR was abandoned while it was completing'])
    }
    if (FAILED_MERGES.includes(pr?.mergeStatus)) {
      noteOutcome('')
      throw new Ended('failed', [`- the completion failed: merge status ${pr.mergeStatus}`])
    }
    return { timeout: [`- the completion was still pending after ${waits.complete}s (status ${pr?.status}, merge status ${pr?.mergeStatus}): check the PR`] }
  })
  noteOutcome('the PR has completed, and only the cleanup was cut short: the lines above say what it completed with')
  const source = landed.lastMergeSourceCommit?.commitId ?? ''
  const target = landed.lastMergeTargetCommit?.commitId ?? ''
  say(`completed: source ${source}, target ${target}, merge strategy ${strategy}`)
  if (source !== head || target !== tip) {
    say(`UNVERIFIED: it completed with source ${source} and target ${target}, but ${head} was verified against ${tip}. The owner must review what landed`)
    return 'unverified'
  }
  return 'completed'
}

/**
 * The ref a run fetches the PR's head into: its own (by PR and process), so it never clobbers
 * another run's, one an earlier run kept, or refs/sdd/archive-head from 0.4.1. It is deleted when
 * the run ends, except once the PATCH was sent, unless the run ends `completed`.
 * @typedef {{ name: string, root: string }} HeadRef
 */

/**
 * @param {Context} ctx
 * @param {Waits} waits
 * @param {HeadRef} ref
 * @returns {Promise<State>}
 */
async function merge(ctx, waits, ref) {
  const { opts } = ctx
  const tip = await checkCheckout(ctx)
  ref.root = ctx.root
  note('ref', ref.name)
  const pr = await settledPr(ctx, waits, tip, ref.name)
  say(`PR ${opts.pr}: head ${pr.head} from ${pr.source}`)
  await checkBased(ctx, tip, pr.head)
  await verify(ctx, tip, pr.head)

  // Step 5. (complete-body refuses autoMerge false too; this stops before reading the policies,
  // and says so as `verified`.)
  let config
  try {
    config = readConfig()
  } catch (error) {
    throw failure('the sdd settings in package.json are invalid:', messageOf(error))
  }
  if (opts.noMerge || !config.autoMerge) {
    say('verified; not completing (--no-merge, or autoMerge is false)')
    return 'verified'
  }

  await checkPolicies(ctx, waits)
  const { url, body } = await completion(ctx, pr, tip)
  // From here the PR may complete, deleting an archive/ source branch, whatever this run sees: the
  // verified commit is kept unless it ends `completed`.
  const patched = await azRest(ctx, 'the completion was being sent or had been, so the PR may have merged: check it on Azure DevOps before running again',
    'patch', url, body)
  if (patched.status !== 0) {
    throw new Ended('failed', [...failure(patched.refused ? 'Azure DevOps refused the completion:' : 'the completion call failed:', patched.err).lines, '- don\'t retry with other options'])
  }
  return confirm(ctx, waits, tip, pr.head, JSON.parse(body).completionOptions.mergeStrategy)
}

// --- the process -------------------------------------------------------------------------------

/** @param {unknown} error */
const messageOf = error => (error instanceof Error ? error.message : String(error)).replace(/[\r\n]+/g, ' ')

/** @param {string} folder */
function removeFolder(folder) {
  try {
    rmSync(folder, { recursive: true, force: true, maxRetries: RM_RETRIES })
  } catch {
    // What can't be removed (a file a virus scanner holds open) stays in the temporary folder.
  }
}

/** Deletes the run's ref, if it was made. Not through run(): a signal doesn't stop the cleanup. @param {HeadRef} ref */
async function deleteRef({ root, name }) {
  try {
    const deleted = await spawned('git', ['-C', root, 'update-ref', '-d', name], { ends: 'late' })
    if (deleted.status === 0 || (await spawned('git', ['-C', root, 'rev-parse', '--verify', '-q', name], { ends: 'late' })).status !== 0) {
      return
    }
    quoted(deleted.err).forEach(print)
  } catch {
    // git can't be started.
  }
  say(`cannot delete ${name}: delete it with \`git update-ref -d ${name}\``)
}

/**
 * Runs a mode, prints how it ended, and returns that.
 * @param {Options} opts
 * @param {Waits} waits
 * @returns {Promise<State>}
 */
async function runMode(opts, waits) {
  const ref = { name: `refs/sdd/archive-pr-${opts.pr}-${process.pid}`, root: '' }
  /** @type {State} */
  let state = 'failed'
  let tmp = ''
  try {
    gitFromPathOnly()
    tmp = NOTES === '' ? scratchFolder('sdd-azure-pr-') : join(NOTES, 'work')
    mkdirSync(tmp, { recursive: true })
    const ctx = await prepare(opts, tmp)
    if (opts.mode === 'merge') {
      state = await merge(ctx, waits, ref)
    } else {
      await (opts.mode === 'find' ? find(ctx) : open(ctx))
      state = 'completed'
    }
  } catch (error) {
    if (error instanceof Ended) {
      error.lines.forEach(print)
      state = error.state
    } else {
      say(`stopped: ${messageOf(error)}`)
    }
    if (state === 'failed' && sent !== '') {
      say(sent)
    }
  }
  if (tmp !== '') {
    // sdd-azure-pr.sh removes its folder, unless it was killed.
    removeFolder(NOTES !== '' && launcherKilled() ? NOTES : tmp)
  }
  if (ref.root !== '' && requested && state !== 'completed') {
    say(`the verified commit is kept as ${ref.name} in this repository, since completing deletes the source branch when it is an archive/ branch; delete the ref with \`git update-ref -d ${ref.name}\` once the PR is settled`)
  } else if (ref.root !== '') {
    await deleteRef(ref)
  }
  return state
}

/**
 * @param {string[]} argv
 * @returns {Promise<number>} the exit status
 */
async function main(argv) {
  // git here must read this script's own repository, and its commits as they are: not what these
  // name, nor what a refs/replace/ entry shows. cleanEnv() in sdd-archive.mjs drops the same GIT_
  // names for verify, and GitHub's tokens too. The last four are sdd-azure-pr.sh's, for this
  // process only.
  if (process.env.SDD_AZURE_PR_PIPE) {
    watchLauncher(process.env.SDD_AZURE_PR_PIPE)
  }
  for (const name of ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_CONFIG', 'SDD_AZURE_PR_EXIT_BASE', 'SDD_AZURE_PR_NOTES', 'SDD_AZURE_PR_PIPE', 'MSYS2_ARG_CONV_EXCL']) {
    delete process.env[name]
  }
  process.env.GIT_NO_REPLACE_OBJECTS = '1'
  // Nobody may be there to answer.
  process.env.GIT_TERMINAL_PROMPT = '0'
  for (const signal of /** @type {const} */ (['SIGINT', 'SIGTERM', 'SIGHUP'])) {
    process.on(signal, () => { stop.abort() })
  }
  let opts
  let waits
  try {
    opts = parse(argv)
    waits = waitsFrom(process.env)
  } catch (error) {
    if (!(error instanceof UsageError)) {
      throw error
    }
    warn(error.message)
    return 2
  }
  callLimit = waits.call
  const state = await runMode(opts, waits)
  if (opts.mode === 'merge') {
    print(`archive-pr: ${state}`)
  }
  // Output that was lost (to a full disk, say) is never a success.
  return (state === 'completed' || state === 'verified') && written ? 0 : 1
}

function isMain() {
  try {
    return process.argv[1] !== undefined && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
  } catch {
    return false
  }
}

// sdd-azure-pr.sh sets SDD_AZURE_PR_EXIT_BASE, and explains it.
const exitBase = process.env.SDD_AZURE_PR_EXIT_BASE
if (exitBase !== undefined || isMain()) {
  process.exitCode = await main(process.argv.slice(2)) + Number(exitBase ?? 0)
}
