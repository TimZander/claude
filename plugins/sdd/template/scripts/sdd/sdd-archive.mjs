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
//       Archives every active change in that order. Stops at the first failure, and before the
//       first when openspec/ has a symbolic link or submodule, on disk or in the index, or the
//       index has another spelling of openspec/, such as OpenSpec/.
//
//   bash sdd-archive.sh verify  [-C <dir>] --base <rev> --result <rev>
//       Is <result> a mechanical archive of <base>? True when every folder it
//       adds under openspec/changes/archive/ archives a change active on <base>,
//       re-running `openspec archive` for those changes on <base> reproduces
//       <result>'s openspec/ tree exactly (every file counts: ignore rules don't
//       apply), and nothing outside openspec/ changed. A reproduction that fails is
//       a failure, never a match; so is a <base> with symbolic links or submodules
//       under openspec/, where the CLI could write outside the checkout, and a <base> or
//       <result> with another spelling of openspec/ or a malformed top folder, which a
//       checkout and git read differently, and a <base> with either, or with a control
//       character in a name, inside openspec/.
//       Right before each archive, in that order, the change's base pins must
//       match the main specs as they are at that moment (unless pins are off in
//       package.json). Unfinished tasks don't fail it: the change is archived as
//       it merged, and each change with any gets a `- note: ` line, printed
//       before the problems (copy them into the archive PR's body).
//       Last line, on every exit path but a usage error: `archive-mechanical: success|
//       failure|not-an-archive-pr`, preceded by `- compared base <sha> with result <sha>`
//       when a comparison ran. Every other line on standard output starts with `- ` or
//       `  | `, so text from the PR (paths, folder names, CLI output) never starts a line.
//       The OpenSpec CLI always comes from this checkout's node_modules.
//
// Reading a GitHub CI log's verdict is sdd-verdict.sh's, installed on GitHub only.
//
// Exit status: 0 success (or not-an-archive-pr, or no active change), 1 failure,
// 2 usage error, 3 internal error, 128+n when signal n stopped it. A signal takes effect once
// the process running at that moment has ended, so that the scratch checkout is removed.
//
// Output from git and the CLI is handled as bytes, one character each (latin1), and written back
// the same way: decoding it as UTF-8 would turn every invalid byte into the same character, so
// two different names could compare equal. bytes() and text() convert.
//
// The CLI's path, the install text and isMain() are also in sdd-specs.mjs, check-specs.mjs or openspec.sh. They
// are repeated here, not imported, so verify still ends with a verdict when another file is
// missing or broken.
import { spawnSync } from 'node:child_process'
import { closeSync, existsSync, lstatSync, mkdtempSync, openSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const CHANGES = 'openspec/changes'
const ARCHIVE = `${CHANGES}/archive`
const CLI = ['node_modules', '@fission-ai', 'openspec', 'bin', 'openspec.js']
const NOT_INSTALLED = 'OpenSpec is not installed. Run /sdd:setup, which installs it when that is safe. Otherwise it is a person\'s decision (.claude/sdd-workflow.md), once they have read the branch\'s package.json, package-lock.json, scripts/sdd/ and any .npmrc: `npm ci --ignore-scripts --include=dev`'
const USAGE = `usage: sdd-archive.sh active [-C <dir>]
       sdd-archive.sh run    [-C <dir>]
       sdd-archive.sh verify [-C <dir>] --base <rev> --result <rev>`
const MAX_QUOTED_LINES = 3
const MAX_CLI_LINES = 5
const RENAME_TRIES = 10
const RENAME_WAIT_MS = 100
const WRITE_WAIT_MS = 10
// For the gate and the CLI in verify. The gate gives the CLI 5 minutes itself.
const STEP_TIMEOUT_MS = 600_000
// What a write fails with when its reader went away.
const READER_GONE = ['EPIPE', 'EOF']
// The first libuv that honours NoDefaultCurrentDirectoryInExePath: Node 22 has it, and no Node 20.
const PATH_ONLY_UV = [1, 48]

/**
 * @typedef {{ out: (line: string) => void, err: (line: string) => void, signal?: () => number }} Io
 *   out and err take one line of bytes (latin1); signal is the number of a signal that arrived, or 0
 * @typedef {{ status: number, output: string }} Result status is -1 when it didn't start or was killed
 * @typedef {{ change: string, folder: string }} Archived
 * @typedef {'success' | 'failure' | 'not-an-archive-pr'} Verdict
 * @typedef {{ config: typeof import('./sdd-config.mjs'), rule: 'default' | 'lowercase' }} NameRules
 */

/** The command can't run here: exit 3, with the message (bytes) as the reason. */
class InternalError extends Error {}

/** A signal stopped the command. */
class Stopped extends Error {
  /** @param {number} signal */
  constructor(signal) {
    super(`signal ${signal}`)
    this.status = 128 + signal
  }
}

/** @param {string} s */
const bytes = s => Buffer.from(s, 'utf8').toString('latin1')
/** @param {string} s */
const text = s => Buffer.from(s, 'latin1').toString('utf8')
/** @param {number} ms */
const sleep = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)

/**
 * An error's message as one line of bytes.
 * @param {unknown} error
 * @returns {string}
 */
function messageOf(error) {
  const message = error instanceof InternalError ? error.message : bytes(error instanceof Error ? error.message : String(error))
  return message.replace(/[\r\n]+/g, ' ')
}

/**
 * Breaks workflow-command syntax in text from the repo: GitHub's `##[` and `::`, and Azure
 * Pipelines' `##vso[` (in any case). A carriage return becomes a space: some log viewers start
 * a line at one.
 * @param {string} line
 */
export function neutralise(line) {
  return line.replace(/\r/g, ' ').replace(/##\[/g, '#\\u0023[').replace(/##(vso)\[/gi, '#\\u0023$1[').replace(/::/g, ':\\u003a')
}

/**
 * A path or folder name for a message: as it is when it is printable ASCII, else as JSON with
 * every invisible character escaped, so nothing in it can start a line.
 * @param {string} name bytes
 * @returns {string} bytes
 */
export function shown(name) {
  if (/^[\x20-\x7e]+$/.test(name) && !/["\\]/.test(name)) {
    return name
  }
  return bytes(JSON.stringify(text(name)).replace(/[\p{C}\p{Zl}\p{Zp}]/gu, x => `\\u{${x.codePointAt(0)?.toString(16)}}`))
}

/**
 * Output as lines, without the line breaks at its end or any NUL.
 * @param {string} output
 * @returns {string[]}
 */
export function linesOf(output) {
  const trimmed = output.replaceAll('\0', '').replace(/[\r\n]+$/, '')
  return trimmed === '' ? [] : trimmed.split(/\r?\n/)
}

/** The entries of `git ... -z` output, where names are never quoted. @param {string} output */
const entriesOf = output => output.split('\0').filter(x => x !== '')
/**
 * The object id that is all of git's standard output, or nothing. Never one line among others: a
 * path that git prints can have line breaks, and what looks like an id between them.
 * @param {string} output
 */
export const idIn = output => /^([0-9a-f]{40}|[0-9a-f]{64})\n?$/.exec(output)?.[1] ?? ''
/** Output's lines that aren't blank. @param {string} output */
const filledLines = output => linesOf(output).filter(x => !/^[ \t\r\v\f]*$/.test(x))
/**
 * Adds items to a list. `push(...items)` passes each as an argument, and fails on very many: a PR
 * can change that many files.
 * @param {string[]} list
 * @param {string[]} items
 */
const addAll = (list, items) => items.forEach(x => { list.push(x) })
/** @param {string} line */
const quoted = line => `  | ${line}`
/** The first lines of a failed step's output, quoted. @param {string} output */
const firstLines = output => filledLines(output).slice(0, MAX_QUOTED_LINES).map(quoted)

/**
 * A failed gate's output as problem lines: its own become `- ` lines; anything else it printed (a
 * stack trace, say) is quoted. Null without a problem line: Node also exits 1 when a script can't
 * load or throws, so then the gate gave no verdict.
 * @param {string} output
 * @returns {string[] | null}
 */
export function gateProblems(output) {
  const lines = filledLines(output).map(x => x.replace(/^sdd-specs: /, '- ')).map(x => (x.startsWith('- ') ? x : quoted(x)))
  return lines.some(x => x.startsWith('- ') && !x.startsWith('- note: ')) ? lines : null
}

// --- child processes -------------------------------------------------------------------------

/**
 * For git where it makes a checkout, or stages one: the whole commit, not the part that the
 * user's sparse checkout (which git copies to a new worktree) would leave; every later edit to it
 * seen, which core.ignoreStat would hide; and no fsmonitor hook, a command from the repository's
 * config.
 */
export const WHOLE_CHECKOUT = ['-c', 'core.sparseCheckout=false', '-c', 'core.ignoreStat=false', '-c', 'core.fsmonitor=false']

/** For git where it checks or stages files: no hook, which could write files or change the index. */
export const NO_HOOKS = ['-c', 'core.hooksPath=/dev/null']

/**
 * For git in a new worktree made with --no-checkout: checks its commit out, as `worktree add` does.
 * Only once AT_TOP has shown that git there works on that folder.
 */
export const CHECK_OUT = ['reset', '-q', '--hard', '--no-recurse-submodules']

/**
 * git arguments that list the settings of every filter; git exits 1 when there are none. Run it in
 * the temporary checkout itself: an includeIf in the config can give that one filters of its own.
 */
export const LIST_FILTERS = ['config', '-z', '--name-only', '--get-regexp', '^filter\\.']

/**
 * git arguments that turn those filters off, so files are checked out and staged as they are. A
 * filter is a command from this clone's config, and .git/info/attributes can apply it to any
 * file: one that edits what git stages made `verify` pass an altered archive.
 * @param {string} output of LIST_FILTERS
 * @returns {string[]}
 */
export function withoutFilters(output) {
  const drivers = [...new Set(entriesOf(output).map(x => x.slice('filter.'.length, x.lastIndexOf('.'))))]
  // Output is bytes, arguments are text: a name that isn't valid UTF-8 can't be passed either.
  const unreachable = drivers.find(x => x.includes('=') || bytes(text(x)) !== x)
  if (unreachable !== undefined) {
    throw new InternalError(`the git filter "${unreachable}" can't be turned off here, because its name has a "=" or isn't valid UTF-8: rename it in git's config`)
  }
  return drivers.flatMap(x => ['clean=', 'smudge=', 'process=', 'required=false'].flatMap(y => ['-c', `filter.${text(x)}.${y}`]))
}

/**
 * git arguments that print only `true` at the top of a checkout's own work tree. A core.worktree
 * in the repository's config, with extensions.worktreeConfig, also holds in a new worktree: git
 * there would read the user's checkout.
 */
export const AT_TOP = ['rev-parse', '--is-inside-work-tree', '--show-prefix']
export const NOT_AT_TOP = 'git reads another folder than the temporary checkout. Is core.worktree set? See `git config --show-origin --get core.worktree`, and unset it'

/**
 * All that the OpenSpec CLI gets of the environment: what it and Node read, and what a program
 * needs to start. A list of what to leave out would miss a secret under a name it doesn't know.
 */
const OPENSPEC_NAMES = new Set([
  'PATH', 'HOME', 'USER', 'LOGNAME', 'SHELL', 'LANG', 'LANGUAGE', 'TZ', 'TMPDIR', 'TMP', 'TEMP', 'LD_LIBRARY_PATH', 'DYLD_LIBRARY_PATH',
  'TERM', 'COLORTERM', 'TERM_PROGRAM', 'NO_COLOR', 'FORCE_COLOR', 'CI', 'TF_BUILD', 'DO_NOT_TRACK', 'EDITOR', 'VISUAL',
  'NODE_ENV', 'NODE_OPTIONS', 'NODE_EXTRA_CA_CERTS', 'NODE_NO_WARNINGS', 'CODEX_HOME', 'OPEN_SPEC_INTERACTIVE', 'ZSH', 'ZSH_CUSTOM', 'PROFILE',
  // Windows. The last keeps it from running a program from the current folder.
  'SYSTEMROOT', 'SYSTEMDRIVE', 'WINDIR', 'COMSPEC', 'PATHEXT', 'OS', 'USERNAME', 'USERPROFILE', 'HOMEDRIVE', 'HOMEPATH', 'APPDATA', 'LOCALAPPDATA',
  'PROGRAMDATA', 'PROGRAMFILES', 'PROGRAMFILES(X86)', 'PROGRAMW6432', 'PSMODULEPATH', 'WT_SESSION', 'MSYSTEM', 'NODEFAULTCURRENTDIRECTORYINEXEPATH',
])
const OPENSPEC_PREFIXES = /^(LC_|XDG_|OPENSPEC_)/

/** The environment for the OpenSpec CLI, with its telemetry off. @returns {Record<string, string>} */
export function openspecEnv() {
  const kept = Object.entries(process.env).filter(([x]) => OPENSPEC_NAMES.has(x.toUpperCase()) || OPENSPEC_PREFIXES.test(x.toUpperCase()))
  return { .../** @type {Record<string, string>} */ (Object.fromEntries(kept)), OPENSPEC_TELEMETRY: '0' }
}

/**
 * Leaves this process only openspecEnv(), before it loads OpenSpec's code itself. What it runs later
 * and needs more (git, a credential) takes a cleanEnv() from before.
 */
export function keepOpenspecEnv() {
  const kept = openspecEnv()
  Object.keys(process.env).filter(x => !(x in kept)).forEach(x => { delete process.env[x] })
  Object.assign(process.env, kept)
}

/**
 * This process's environment for git and sdd's own scripts: no GitHub tokens, no LFS downloads, and commits read as
 * they are, not as a refs/replace/ entry shows them. Nor any name that points git at another
 * repository, work tree or index than the folder it runs in: a git hook sets some (pre-commit,
 * GIT_INDEX_FILE), and so does an alias for a bare repository. With GIT_WORK_TREE set, `verify`
 * compared the user's checkout with itself, and passed. Nor GIT_CONFIG, which changes what `git
 * config` reads and nothing else does: LIST_FILTERS wouldn't see the filters that `git add` runs.
 * @returns {NodeJS.ProcessEnv}
 */
export function cleanEnv() {
  const unwanted = [
    'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_CONFIG',
    'GITHUB_TOKEN', 'GH_TOKEN', 'SDD_ARCHIVE_EXIT_BASE',
  ]
  // Windows ignores the case of these names, but a copy of process.env doesn't.
  const nameOf = (/** @type {string} */ x) => (process.platform === 'win32' ? x.toUpperCase() : x)
  const kept = Object.entries(process.env).filter(([x]) => !unwanted.includes(nameOf(x)))
  return { ...Object.fromEntries(kept), GIT_LFS_SKIP_SMUDGE: '1', GIT_NO_REPLACE_OBJECTS: '1' }
}

/**
 * Makes Windows find git on PATH only. By default Node first looks for git.exe in the folder git
 * is to run in, so one committed to the repository would run. Every script calls this before its
 * first git. Throws on a Node that would ignore the setting, or whose libuv version can't be
 * read. Elsewhere it does nothing. It doesn't vet PATH itself: `npm run` puts the repository's
 * node_modules/.bin first there, and a git.exe in that folder still runs.
 * @param {{ platform: string, node: string, uv: string | undefined, env: Record<string, string | undefined> }} [on]
 */
export function gitFromPathOnly({ platform, node, uv, env } = { platform: process.platform, node: process.version, uv: process.versions.uv, env: process.env }) {
  if (platform !== 'win32') {
    return
  }
  const [major, minor] = (/^(\d+)\.(\d+)\./.exec(uv ?? '') ?? []).slice(1).map(Number)
  const honoured = major > PATH_ONLY_UV[0] || (major === PATH_ONLY_UV[0] && minor >= PATH_ONLY_UV[1])
  if (!honoured) {
    throw new InternalError(`Node.js ${node} on Windows can run a git.exe from the repository instead of the installed git: use Node.js ^22.13.0 || >=23.5.0`)
  }
  env.NoDefaultCurrentDirectoryInExePath = '1'
}

/**
 * Runs git and returns its standard output; its errors go to ours, or nowhere with quiet.
 * Throws when git can't be started or takes too long, unless quiet.
 * @param {string[]} args
 * @param {{ quiet?: boolean }} [options]
 * @returns {Result}
 */
function git(args, { quiet = false } = {}) {
  const ran = spawnSync('git', args, {
    env: cleanEnv(), timeout: STEP_TIMEOUT_MS, encoding: 'latin1', maxBuffer: Infinity, stdio: ['ignore', 'pipe', quiet ? 'ignore' : 'inherit'],
  })
  if (ran.error && !quiet) {
    throw new InternalError(`cannot run git: ${messageOf(ran.error)}`)
  }
  return { status: ran.status ?? -1, output: ran.stdout ?? '' }
}

/**
 * Runs git for an answer: its standard output, apart from its errors and warnings. A warning can
 * hold a path from the commit, so it must never be read as the answer, nor printed unquoted.
 * @param {string[]} args
 * @returns {Result & { said: string }}
 */
function answer(args) {
  const ran = spawnSync('git', args, { env: cleanEnv(), timeout: STEP_TIMEOUT_MS, encoding: 'latin1', maxBuffer: Infinity, stdio: ['ignore', 'pipe', 'pipe'] })
  return { status: ran.status ?? -1, output: ran.stdout ?? '', said: ran.error ? messageOf(ran.error) : ran.stderr ?? '' }
}

/**
 * Runs a program with its output and errors in one file, so they stay in the order they were
 * written, and returns them. It is ended after STEP_TIMEOUT_MS.
 * @param {string} log a scratch file
 * @param {string} command
 * @param {string[]} args
 * @param {{ cwd?: string, env?: Record<string, string> }} [options]
 * @returns {Result}
 */
function merged(log, command, args, options = {}) {
  const fd = openSync(log, 'w')
  let ran
  try {
    ran = spawnSync(command, args, { env: cleanEnv(), timeout: STEP_TIMEOUT_MS, ...options, stdio: ['ignore', fd, fd] })
  } finally {
    closeSync(fd)
  }
  const output = readFileSync(log, 'latin1')
  const why = ran.error ? messageOf(ran.error) : ran.signal ? `stopped by ${ran.signal}` : ''
  return { status: ran.status ?? -1, output: why === '' ? output : `${output}\n${why}` }
}

/**
 * Stops the command if a signal arrived. Children are waited for without the event loop, so a
 * signal is only seen when the loop gets a turn, here.
 * @param {Io} io
 */
async function checkSignal(io) {
  await new Promise(done => setImmediate(done))
  const signal = io.signal?.() ?? 0
  if (signal !== 0) {
    throw new Stopped(signal)
  }
}

// --- the file system ---------------------------------------------------------------------------

/**
 * Renames a folder. On Windows, a virus scanner or indexer holding one of its new files open
 * makes that fail for a moment, so there it is tried again. The options are for tests.
 * @param {string} from
 * @param {string} to
 * @param {{ attempt?: (from: string, to: string) => void, platform?: string, wait?: (ms: number) => void }} [options]
 */
export function rename(from, to, { attempt = renameSync, platform = process.platform, wait = sleep } = {}) {
  for (let tries = 1; ; tries++) {
    try {
      attempt(from, to)
      return
    } catch (error) {
      const code = /** @type {NodeJS.ErrnoException} */ (error).code ?? ''
      if (platform !== 'win32' || tries >= RENAME_TRIES || !['EPERM', 'EACCES', 'EBUSY'].includes(code)) {
        throw error
      }
      wait(RENAME_WAIT_MS)
    }
  }
}

/** Names in a folder, as `ls` lists them: no dot files, none if it isn't there. @param {string} dir */
function listed(dir) {
  return existsSync(dir) ? readdirSync(dir).filter(x => !x.startsWith('.')) : []
}

/** Is it a folder, or a link to one? A link that dangles or loops isn't. @param {string} path */
function isFolder(path) {
  try {
    return statSync(path).isDirectory()
  } catch {
    return false
  }
}

/**
 * Makes a scratch folder where `mktemp -d` would, and returns its absolute path.
 * @param {string} prefix
 */
export function scratchFolder(prefix) {
  const parent = process.env.TMPDIR || (process.platform === 'win32' ? tmpdir() : '/tmp')
  return mkdtempSync(join(resolve(parent), prefix))
}

// --- the repository ----------------------------------------------------------------------------

/** @param {string} dir */
function rootOf(dir) {
  const { status, output } = git(['-C', dir, 'rev-parse', '--show-toplevel'])
  if (status !== 0) {
    throw new InternalError(`${bytes(dir)} is not a git repository`)
  }
  return text(output.replace(/\n+$/, ''))
}

/**
 * sdd-config.mjs and the repository's change-name rule, from this checkout's package.json
 * (never the PR's). Imported here, not at the top, so verify still ends with a verdict when
 * that file is missing or broken.
 * @param {Io} io
 * @returns {Promise<NameRules>}
 */
async function nameRules(io) {
  let reason = 'cannot load sdd-config.mjs: re-run /sdd:init'
  try {
    const config = await import('./sdd-config.mjs')
    if (typeof config.commitFlaws !== 'function' || typeof config.listOpenspec !== 'function') {
      throw new Error('it is from an older sdd than sdd-archive.mjs')
    }
    reason = 'invalid sdd settings in package.json'
    return { config, rule: /** @type {NameRules['rule']} */ (config.readConfig().changeNames) }
  } catch (error) {
    io.err(neutralise(`sdd-config: ${messageOf(error)}`))
    throw new InternalError(reason)
  }
}

/**
 * The active changes in a working tree, in archive order, and whether every name is valid.
 * @param {Io} io
 * @param {string} root
 * @returns {Promise<{ names: string[], ok: boolean, config: NameRules['config'] }>}
 */
async function activeIn(io, root) {
  const { config, rule } = await nameRules(io)
  const changes = join(root, CHANGES)
  const folders = isFolder(changes)
    ? readdirSync(changes, { withFileTypes: true })
      .filter(x => x.name !== 'archive' && !x.name.startsWith('.'))
      // Only a link is looked up by name: a folder name that isn't valid UTF-8 can't be, and
      // must be refused below, not skipped.
      .filter(x => x.isDirectory() || (x.isSymbolicLink() && isFolder(join(changes, x.name))))
      .map(x => bytes(x.name)).sort()
    : []
  const bad = folders.filter(x => !config.isValidChangeName(x, rule))
  bad.forEach(x => io.err(neutralise(`sdd-archive: not a valid change name: ${shown(x)}`)))
  return { names: folders.filter(x => !bad.includes(x)), ok: bad.length === 0, config }
}

/**
 * Every folder of a commit. Not only those under a path: git finds nothing there when a malformed
 * commit lists its names out of order, and the PR would read as one that archives nothing.
 * @param {string} commit
 */
const foldersOf = commit => ['ls-tree', '-r', '-d', '-z', '--name-only', '--full-tree', '--end-of-options', commit]

/**
 * The names of the folders directly under dir.
 * @param {string[]} folders
 * @param {string} dir
 * @returns {string[]}
 */
function directlyIn(folders, dir) {
  return folders.filter(x => x.startsWith(`${dir}/`)).map(x => x.slice(dir.length + 1)).filter(x => !x.includes('/')).sort()
}

/**
 * @param {string} root
 * @param {string} rev
 * @param {string} what
 */
function commitOf(root, rev, what) {
  const { status, output } = git(['-C', root, 'rev-parse', '--verify', '--quiet', '--end-of-options', `${rev}^{commit}`])
  if (status !== 0) {
    throw new InternalError(`${what} is not a commit`)
  }
  return output.trim()
}

/**
 * The paths a PR changes outside openspec/. A submodule counts whatever .gitmodules or the git
 * settings say to ignore: a PR that moves one isn't only an archive.
 * @param {string} root
 * @param {string} base
 * @param {string} result
 * @returns {string[]}
 */
function changedOutside(root, base, result) {
  const { status, output } = git(['-C', root, 'diff', '--no-renames', '--name-only', '--ignore-submodules=none', '-z', '--end-of-options', base, result])
  // A failed diff must never read as "nothing outside".
  if (status !== 0) {
    throw new InternalError(`git diff ${base} ${result} failed, so what the PR changes outside openspec/ is unknown`)
  }
  return entriesOf(output).filter(x => !x.startsWith('openspec/'))
}

/**
 * The symbolic links (on Windows, junctions too) at or under a path on disk, tracked or not.
 * @param {string} root
 * @param {string} path from root, with slashes
 * @returns {string[]} their paths from root (bytes)
 */
export function linksOnDisk(root, path) {
  const stat = lstatSync(join(root, path), { throwIfNoEntry: false })
  if (stat?.isSymbolicLink()) {
    return [bytes(path)]
  }
  return stat?.isDirectory() ? readdirSync(join(root, path)).flatMap(x => linksOnDisk(root, `${path}/${x}`)) : []
}

/**
 * What a git command lists, for a check of it. A failure is never read as an empty list.
 * @param {string} root
 * @param {string} what
 * @param {string[]} args
 * @returns {string}
 */
function listing(root, what, args) {
  const { status, output } = git(['-C', root, ...args])
  if (status !== 0) {
    throw new InternalError(`git ${args[0]} failed, so what ${what} holds is unknown`)
  }
  return output
}

/**
 * A problem line for each reason not to archive in an openspec/, after one that says what to do.
 * `openspec archive` writes through a capability folder that is a link, outside the checkout, and
 * the link itself stays as it was, so comparing trees doesn't show it.
 * @param {string} where
 * @param {import('./sdd-config.mjs').Flaw[]} flaws
 * @returns {string[]}
 */
function flawProblems(where, flaws) {
  return flaws.length === 0 ? [] : [
    `- ${where} can't be archived as it is, so nothing was. Fix these there first (replace a link with the files it points to):`,
    ...flaws.map(x => `- ${x.what}: ${shown(x.name)}`),
  ]
}

// --- commands ----------------------------------------------------------------------------------

/**
 * @param {Io} io
 * @param {string} dir
 */
async function cmdActive(io, dir) {
  const { names, ok } = await activeIn(io, rootOf(dir))
  await checkSignal(io)
  names.forEach(x => io.out(x))
  return ok ? 0 : 1
}

/**
 * @param {Io} io
 * @param {string} dir
 */
async function cmdRun(io, dir) {
  const root = rootOf(dir)
  const { names, ok, config } = await activeIn(io, root)
  if (!ok) {
    return 1
  }
  if (names.length === 0) {
    io.out('no active change')
    return 0
  }
  const cli = join(root, ...CLI)
  if (!existsSync(cli)) {
    io.err(`sdd-archive: ${NOT_INSTALLED}`)
    return 1
  }
  const flaws = config.indexFlaws(listing(root, 'the index', ['ls-files', '-s', '-z']))
  const onDisk = linksOnDisk(root, 'openspec').filter(x => !flaws.some(y => y.name === x))
  const problems = flawProblems('this checkout (its files or its index)', [...flaws, ...onDisk.map(name => ({ what: 'symbolic link or submodule', name }))])
  if (problems.length > 0) {
    problems.forEach(x => io.err(neutralise(x)))
    return 1
  }
  await checkSignal(io)
  for (const name of names) {
    io.out(`archiving ${name}`)
    const { status, error } = spawnSync(process.execPath, [cli, 'archive', name, '--yes'], {
      cwd: root, env: openspecEnv(), stdio: ['ignore', 'inherit', 'inherit'],
    })
    // Before its status is judged: the signal may have stopped the CLI too.
    await checkSignal(io)
    if (status !== 0) {
      if (error) {
        io.err(neutralise(`sdd-archive: ${messageOf(error)}`))
      }
      io.err(`sdd-archive: \`openspec archive ${name}\` failed; later changes were not archived`)
      return 1
    }
  }
  return 0
}

/**
 * @param {Io} io
 * @param {string} dir
 * @param {string} baseRev
 * @param {string} resultRev
 * @returns {Promise<Verdict>}
 */
async function cmdVerify(io, dir, baseRev, resultRev) {
  const root = rootOf(dir)
  const base = commitOf(root, baseRev, 'base')
  const result = commitOf(root, resultRev, 'result')
  const compared = `- compared base ${base} with result ${result}`

  const baseFolders = entriesOf(listing(root, 'the base', foldersOf(base)))
  const before = new Set(directlyIn(baseFolders, ARCHIVE))
  const added = directlyIn(entriesOf(listing(root, 'the result', foldersOf(result))), ARCHIVE).filter(x => !before.has(x))
  if (added.length === 0) {
    await checkSignal(io)
    io.out(compared)
    return 'not-an-archive-pr'
  }

  const { config, rule } = await nameRules(io)
  const active = new Set(directlyIn(baseFolders, CHANGES).filter(x => x !== 'archive' && config.isValidChangeName(x, rule)))
  /** @type {string[]} */
  const problems = []
  /** @type {Map<string, string>} change → its archive folder */
  const archived = new Map()
  for (const folder of added) {
    const change = config.archivedChangeName(folder, active, rule)
    if (change === null) {
      problems.push(`- ${shown(folder)} is not a dated archive folder of a valid change name`)
    } else if (!active.has(change)) {
      problems.push(`- ${folder} archives ${change}, which is not an active change on the base`)
    } else if (archived.has(change)) {
      problems.push(`- ${change} is archived more than once`)
    } else {
      archived.set(change, folder)
    }
  }
  addAll(problems, changedOutside(root, base, result).map(x => `- changed outside openspec/: ${shown(x)}`))
  addAll(problems, flawProblems('the base', config.commitFlaws(listing(root, 'the base', config.listTop(base)), listing(root, 'the base', config.listOpenspec(base)))))
  // Under openspec/, the comparison below sees any difference. It reads one entry named openspec.
  addAll(problems, flawProblems('the result', config.commitFlaws(listing(root, 'the result', config.listTop(result)))))

  let status = problems.length === 0 ? 0 : 1
  if (status === 0) {
    if (!existsSync(join(root, ...CLI))) {
      throw new InternalError(NOT_INSTALLED)
    }
    const changes = [...archived].map(([change, folder]) => ({ change, folder })).sort((a, b) => (a.change < b.change ? -1 : 1))
    // Its status counts as much as its lines: a reproduction that failed part way must never
    // leave a partial tree to pass for a match. The gate's notes (unfinished tasks) come back
    // apart from the problems, so no line in them can hide or stand in for a problem.
    const reproduced = await reproduce(io, root, base, result, changes)
    await checkSignal(io)
    status = reproduced.status
    addAll(problems, reproduced.lines)
    reproduced.notes.filter(x => x.startsWith('- note: ')).forEach(x => io.out(neutralise(x)))
  }

  problems.forEach(x => io.out(neutralise(x)))
  // 3 is this checkout failing (git, the file system), not a verdict on the PR.
  if (status === 3) {
    throw new InternalError('cannot re-run the archives in this checkout')
  }
  io.out(compared)
  return status === 0 && problems.length === 0 ? 'success' : 'failure'
}

/**
 * Re-runs the archives on a checkout of base and compares its openspec/ tree with result's.
 * Adds a problem line for each difference, none on a match. Its status is 0 on a match, 1 when
 * the result isn't a faithful archive, 3 when this checkout can't do the reproduction (each
 * failure adds its reason first). A problem with the PR found before this checkout failed keeps
 * the 1, so it is never mistaken for a local failure to retry.
 * @param {Io} io
 * @param {string} root
 * @param {string} base
 * @param {string} result
 * @param {Archived[]} changes
 * @returns {Promise<{ status: number, lines: string[], notes: string[] }>}
 */
async function reproduce(io, root, base, result, changes) {
  /** @type {string[]} */
  const lines = []
  /** @type {string[]} */
  const notes = []
  const done = (/** @type {number} */ status) => ({ status, lines, notes })
  // This checkout failed: its reason, then what the tool said. A line that is already there is
  // a problem with the PR.
  const failedHere = (/** @type {string} */ reason, /** @type {string} */ said) => {
    const status = lines.length === 0 ? 3 : 1
    lines.push(reason, ...firstLines(said))
    return done(status)
  }
  let scratch = ''
  try {
    scratch = scratchFolder('sdd-archive-')
  } catch (error) {
    return failedHere('- cannot make a scratch directory:', messageOf(error))
  }
  const checkout = join(scratch, 'base')
  const step = async (/** @type {string} */ command, /** @type {string[]} */ args, /** @type {{ cwd?: string, env?: Record<string, string> }} */ options = {}) => {
    const ran = merged(join(scratch, 'log'), command, args, options)
    await checkSignal(io)
    return ran
  }
  try {
    const add = await step('git', ['-C', root, ...NO_HOOKS, ...WHOLE_CHECKOUT, 'worktree', 'add', '-q', '--no-checkout', '--detach', '--end-of-options', checkout, base])
    if (add.status !== 0) {
      return failedHere('- cannot check out the base:', add.output)
    }
    if (git(['-C', checkout, ...AT_TOP]).output.trim() !== 'true') {
      return failedHere(`- ${NOT_AT_TOP}`, '')
    }
    const filters = git(['-C', checkout, ...LIST_FILTERS])
    if (filters.status > 1 || filters.status < 0) {
      return failedHere('- cannot list the git filters of this repository:', '')
    }
    const asCommitted = [...NO_HOOKS, ...WHOLE_CHECKOUT, ...withoutFilters(filters.output)]
    const files = await step('git', ['-C', checkout, ...asCommitted, ...CHECK_OUT])
    if (files.status !== 0) {
      return failedHere('- cannot check out the base:', files.output)
    }

    for (const { change, folder } of changes) {
      // Pins, against the main specs as the archives before it left them. A passing gate
      // prints only notes (unfinished tasks).
      const gate = await step(process.execPath, [join(SCRIPT_DIR, 'sdd-specs.mjs'), 'gate', '--cli-root', root, '--dir', checkout, '--change', change])
      const stale = gate.status === 1 ? gateProblems(gate.output) : null
      if (gate.status === 0) {
        addAll(notes, linesOf(gate.output))
      } else if (stale !== null) {
        addAll(lines, stale)
      } else {
        // 2 (usage), 3 (internal), killed, or 1 without a verdict: the gate couldn't run here.
        return failedHere(`- the base-pin gate could not run for ${change}:`, gate.output)
      }

      const before = new Set(listed(join(checkout, ARCHIVE)))
      const archive = await step(process.execPath, [join(root, ...CLI), 'archive', change, '--yes'], { cwd: checkout, env: openspecEnv() })
      if (archive.status === -1) {
        return failedHere(`- \`openspec archive ${change}\` did not start, or was stopped:`, archive.output)
      }
      if (archive.status !== 0) {
        lines.push(`- \`openspec archive ${change}\` fails on the base:`, ...filledLines(archive.output).slice(-MAX_CLI_LINES).map(quoted))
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
          return failedHere(`- cannot rename the archive folder of ${change} to ${folder}:`, messageOf(error))
        }
      }
    }

    // -f: no ignore rule (.gitignore, info/exclude, core.excludesFile; bin/, packages/...)
    // may drop a file the archives wrote: the comparison is with all a faithful archive holds.
    const staged = await step('git', ['-C', checkout, ...asCommitted, 'add', '-A', '-f', '--', 'openspec'])
    if (staged.status !== 0) {
      return failedHere('- cannot stage the reproduced openspec/:', staged.output)
    }
    // It reads files again that changed right before they were staged, so it needs the same options.
    const tree = answer(['-C', checkout, ...asCommitted, 'write-tree', '--prefix=openspec/'])
    await checkSignal(io)
    const got = idIn(tree.output)
    if (tree.status !== 0 || got === '') {
      return failedHere('- cannot read the reproduced openspec/:', tree.said)
    }
    // The result has an openspec/, since it adds an archive folder there.
    const wanted = answer(['-C', root, 'rev-parse', '--verify', '--end-of-options', `${result}:openspec`])
    await checkSignal(io)
    const want = idIn(wanted.output)
    if (wanted.status !== 0 || want === '') {
      return failedHere('- cannot read the result\'s openspec/:', wanted.said)
    }
    if (got !== want) {
      const stat = git(['-C', root, 'diff', '--stat', '--end-of-options', got, want], { quiet: true })
      lines.push('- re-running the archives on the base does not reproduce the result\'s openspec/:')
      addAll(lines, linesOf(stat.output).map(quoted))
    }
    return done(lines.length === 0 ? 0 : 1)
  } catch (error) {
    if (error instanceof Stopped) {
      throw error
    }
    return failedHere('- the reproduction stopped:', messageOf(error))
  } finally {
    git(['-C', root, 'worktree', 'remove', '--force', checkout], { quiet: true })
    try {
      rmSync(scratch, { recursive: true, force: true, maxRetries: 5 })
    } catch {
      // Left in the temporary folder: never a reason to change the verdict.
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
 * The command line: its exit status, its lines written with io.out and io.err.
 * @param {string[]} argv
 * @param {Io} io
 * @returns {Promise<number>}
 */
export async function run(argv, io) {
  const [command, ...args] = argv
  let dir = '.'
  if (args[0] === '-C') {
    dir = args[1] ?? ''
    args.splice(0, 2)
  }
  const revs = command === 'verify' ? verifyArgs(args) : null
  if (dir === '' || (revs === null && !(['active', 'run'].includes(command) && args.length === 0))) {
    io.err(USAGE)
    return 2
  }
  /** @type {Verdict} */
  let verdict = 'failure'
  let status = 3
  try {
    gitFromPathOnly()
    if (revs !== null) {
      verdict = await cmdVerify(io, dir, revs.base, revs.result)
      status = verdict === 'failure' ? 1 : 0
    } else {
      status = command === 'run' ? await cmdRun(io, dir) : await cmdActive(io, dir)
    }
  } catch (error) {
    if (error instanceof Stopped) {
      status = error.status
    } else {
      const reason = neutralise(messageOf(error))
      io.err(`sdd-archive: ${reason}`)
      if (revs !== null) {
        io.out(`- reason: ${reason}`)
      }
    }
  }
  // The only place a verdict is printed, so verify always ends with one, whatever stopped it.
  if (revs !== null) {
    io.out(`archive-mechanical: ${verdict}`)
  }
  return status
}

/**
 * Writes a whole line of bytes before returning, so lines keep their order with each other and
 * with a child's output. False when it couldn't be written. A reader that went away is no
 * failure: it didn't want the rest.
 * @param {number} fd
 * @param {string} line
 * @returns {boolean}
 */
export function writeLine(fd, line) {
  let rest = Buffer.from(`${line}\n`, 'latin1')
  while (rest.length > 0) {
    try {
      rest = rest.subarray(writeSync(fd, rest))
    } catch (error) {
      const code = /** @type {NodeJS.ErrnoException} */ (error).code ?? ''
      if (code !== 'EAGAIN') {
        return READER_GONE.includes(code)
      }
      sleep(WRITE_WAIT_MS)
    }
  }
  return true
}

/**
 * Runs the command line with the process's own streams and signals.
 * @param {string[]} argv
 */
async function main(argv) {
  let received = 0
  for (const signal of /** @type {const} */ (['SIGINT', 'SIGTERM', 'SIGHUP'])) {
    process.on(signal, (_, number) => { received ||= number })
  }
  let written = true
  const status = await run(argv, {
    out: x => { written = writeLine(1, x) && written },
    err: x => { writeLine(2, x) },
    signal: () => received,
  })
  // Output that was lost (to a full disk, say) is never a success.
  return status === 0 && !written ? 3 : status
}

function isMain() {
  try {
    return process.argv[1] !== undefined && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
  } catch {
    return false
  }
}

// sdd-archive.sh sets SDD_ARCHIVE_EXIT_BASE, and explains it.
const exitBase = process.env.SDD_ARCHIVE_EXIT_BASE
if (exitBase !== undefined || isMain()) {
  process.exitCode = await main(process.argv.slice(2)) + Number(exitBase ?? 0)
}
