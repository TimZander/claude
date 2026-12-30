// Runs from an installed plugin, and runs nothing from the checkout it checks. The start-work and
// sdd plugins each ship this file, byte for byte the same (test_check-above.mjs compares them):
// start-work.sh --sdd-setup and sdd-setup-check.mjs run it.
//
//   node check-above.mjs <checkout> <commit> [--at-commit]
//
// A worktree is inside the main checkout, whose branch can be anything. Could a folder above
// <checkout> change what its setup (npm ci, then the installed OpenSpec) runs? <commit> is the
// default branch's tip. --at-commit says that the checkout is at it, with no changes; without it,
// the checkout may be any branch. In every folder above:
//   - a package.json with `workspaces`: npm may then use that folder's package.json, lock file
//     and .npmrc. Any list counts, also one that doesn't match the checkout;
//   - when the checkout has no package.json, a package.json or node_modules: npm uses that folder;
//   - a repository git can't read: it may be this one's.
// In the folders of this repository's own checkouts only, since one further up is the user's own
// (that includes a repository around this one, whose branch isn't checked):
//   - a package.json that names a node or an npm (CHOICES), unless the checkout's own settles that
//     choice or is the same: Corepack, mise, proto and fnm look upwards;
//   - a committed node_modules, in any spelling a disk may take for it: npm puts its .bin on PATH
//     for install scripts, and Node looks for missing modules there. A repository in between,
//     such as a submodule that branch adds, counts as well;
//   - a file with which a version manager, or Corepack, chooses node or npm, unless it is
//     <commit>'s and holds nothing but versions and settings known not to name another file.
// The checkout's own files of that last kind are compared, too: git status doesn't show an ignored
// one. Without --at-commit they can't name another file either, nor be missing.
//
// With no problem it prints `ok` and exits 0. Else it prints a line for each and exits 20; one about
// a folder above starts with `above this checkout: `. When it can't check, it says why on stderr and
// exits 3, or, if it had found problems by then, in a first line before theirs. Node itself exits 1
// when it breaks off. It needs git 2.24 or later.
//
// Names come from an unreviewed branch and end up in a note that an agent repeats, so anything in
// them but plain path characters is printed as `?`.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { lstatSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path'

const PROBLEMS_FOUND = 20
const COULD_NOT_CHECK = 3
const MAX_GIT_BYTES = 256 * 1024 * 1024
const MAX_GIT_MS = 120_000
const MAX_REASON = 500
const SHA256_LENGTH = 64
/** What asdf, mise (rtx before), proto, nodenv, Volta and Corepack read, at the top of a folder. */
const CHOOSERS = /^(\.tool-versions|\.?mise(\..+)?\.(toml|lock)|\.?mise|\.miserc(\..+)?\.toml|\.rtx(\..+)?\.toml|\.rtx|\.node-version|\.nvmrc|\.prototools(\..+)?|\.protolock(\..+)?|\.volta|\.corepack\.env)$/i
/** The same in a folder's .config/. */
const CHOOSERS_IN_CONFIG = /^(mise(\..+)?\.(toml|lock)|mise|miserc(\..+)?\.toml)$/i
/** Where a package.json names a node or an npm, or a file that does. */
const CHOICES = ['packageManager', 'devEngines.packageManager', 'devEngines.runtime', 'engines.node', 'engines.npm', 'volta.node', 'volta.npm', 'volta.extends']

/** A version, not a path: `path:` is the one prefix that names a folder. */
const VERSION = /^(?!.*\.\.)((latest|lts|ref|tag|branch|rev|prefix|sub-\d+):)?(?!~\/)[\w^~<>=*][\w.+*@/^~<>= |-]*$/i
/** A tool, such as node, npm:@scope/name or go:github.com/owner/name. */
const TOOL = /^(?!.*(\.\.|:[./~]))[\w@][\w@:/.-]*$/
/** A setting's value: a switch, a number, a duration, or the name of a tool. */
const WORD = /^([\w@][\w@:/.-]*)?$/
/** Below a tool, beside `version`: none names a file or a program. */
const TOOL_OPTIONS = ['os', 'corepack', 'bundled-npm']
/** mise's and proto's settings that name no file, program or address. Others go to a person. */
const SETTINGS = [
  'experimental', 'lockfile', 'locked', 'auto_install', 'exec_auto_install', 'not_found_auto_install', 'task.run_auto_install',
  'task_run_auto_install', 'jobs', 'yes', 'quiet', 'verbose', 'color', 'pin', 'http_timeout', 'fetch_remote_versions_timeout',
  'disable_tools', 'enable_tools', 'disable_backends', 'idiomatic_version_file', 'idiomatic_version_file_enable_tools',
  'idiomatic_version_file_disable_tools', 'legacy_version_file', 'legacy_version_file_disable_tools', 'node.corepack', 'node.compile',
  'node.flavor', 'node.gpg_verify', 'install_before', 'minimum_release_age', 'status.missing_tools', 'status.show_env',
  'status.show_tools', 'status.truncate',
  'auto-install', 'auto-clean', 'builtin-backends', 'builtin-tools', 'cache-duration', 'community-tools', 'detect-strategy', 'pin-latest',
  'telemetry', 'unstable-lockfile',
]
/** The parts of TOML that are read: no escapes, no string over several lines, no array in an array. */
const STRING = String.raw`"[^"\\]*"|'[^']*'`
const KEY = String.raw`(?:[\w-]+|${STRING})(?:\s*\.\s*(?:[\w-]+|${STRING}))*`
const ITEM = String.raw`(?:${STRING}|[\w.+-]+)`
const VALUE = String.raw`(?:${ITEM}|\[\s*(?:${ITEM}\s*(?:,\s*${ITEM}\s*)*(?:,\s*)?)?\])`
const PAIR = String.raw`(${KEY})\s*=\s*(${VALUE})`
const HEADER = new RegExp(String.raw`^\[{1,2}\s*(${KEY})\s*\]{1,2}$`)
const ASSIGNMENT = new RegExp(`^${PAIR}$`)
const INLINE_TABLE = new RegExp(String.raw`^(${KEY})\s*=\s*\{\s*(${PAIR}\s*(?:,\s*${PAIR}\s*)*)?\}$`)
/** Any other, such as COREPACK_HOME, can be a path. */
const COREPACK_SETTINGS = /^COREPACK_(ENABLE_\w+|DEFAULT_TO_LATEST|INTEGRITY_KEYS|NPM_(REGISTRY|TOKEN|USERNAME|PASSWORD))$/

const [given, commit, mode] = process.argv.slice(2)
const checkout = resolve(given ?? '')
const atCommit = mode === '--at-commit'
/** @type {string[]} */
const problems = []

/** @param {string} path */
const shown = path => path.replaceAll('\\', '/').replace(/[^\w./:~+@-]/g, '?')

/** A path for a message: from the checkout, or marked as above it. @param {string} path */
function named(path) {
  const inside = relative(checkout, path)
  return inside.startsWith('..') || isAbsolute(inside) ? `above this checkout: ${shown(path)}` : shown(inside)
}

/** Why something failed, safe in a line of output. @param {unknown} error */
const reasonOf = error => (error instanceof Error ? error.message : String(error)).replace(/[^\x20-\x7e]|`/g, ' ').slice(0, MAX_REASON)

/** Runs git from this process's own folder: Windows looks for a program in the current one first. @param {string} folder @param {string[]} args */
function git(folder, args) {
  const { status, stdout, stderr, error } = spawnSync('git', ['-c', 'core.fsmonitor=false', '-c', 'credential.interactive=never', '-C', folder, ...args], {
    env: { ...process.env, LC_ALL: 'C' }, maxBuffer: MAX_GIT_BYTES, timeout: MAX_GIT_MS, stdio: ['ignore', 'pipe', 'pipe'],
  })
  if (error || status !== 0) {
    throw new Error(`git ${args[0]} failed: ${error?.message ?? stderr.toString().trim()} (in ${shown(folder)})`)
  }
  return stdout
}

/** What is at this path itself, never through a link. @param {string} path */
function kindOf(path) {
  try {
    const stat = lstatSync(path)
    return stat.isDirectory() ? 'folder' : stat.isFile() ? 'file' : 'other'
  } catch (error) {
    if (error?.code === 'ENOENT' || error?.code === 'ENOTDIR') {
      return 'absent'
    }
    throw error
  }
}

/** The git directory a checkout shares with its worktrees, as an identity: paths can differ in case or go through a link. @param {string} folder */
function repositoryOf(folder) {
  const stat = statSync(resolve(folder, git(folder, ['rev-parse', '--git-common-dir']).toString().trim()), { bigint: true })
  return `${stat.dev}:${stat.ino}`
}

/** Every path under this one that isn't itself a folder; the path itself when it isn't one. @param {string} path @returns {string[]} */
function filesUnder(path) {
  return kindOf(path) === 'folder' ? readdirSync(path).flatMap(x => filesUnder(join(path, x))) : [path]
}

/** A name as a disk may take it: one may ignore case, macOS some more characters, and Windows dots at the end. @param {string} name */
const plain = name => name.replaceAll('\u017f', 's')
  .replace(/[\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]/g, '').toLowerCase().replace(/[. ]+$/, '')

/** Is this what chooses node or npm? @param {string} first part of a path from a folder's top @param {string} [second] */
const isChooser = (first, second) => CHOOSERS.test(plain(first)) || (plain(first) === '.config' && second !== undefined && CHOOSERS_IN_CONFIG.test(plain(second)))

/** @param {string} folder */
function choosersIn(folder) {
  return readdirSync(folder)
    .flatMap(x => (plain(x) === '.config' && statSync(join(folder, x), { throwIfNoEntry: false })?.isDirectory() ? readdirSync(join(folder, x)).map(y => [x, y]) : [[x]]))
    .filter(([first, second]) => isChooser(first, second))
    .flatMap(x => filesUnder(join(folder, ...x)))
}

/** @type {Map<string, string> | undefined} */
let ids
/** The id of each ordinary file <commit> holds, by path from its top. */
function committed() {
  ids ??= new Map(git(checkout, ['ls-tree', '-r', '-z', '--full-tree', '--end-of-options', commit]).toString().split('\0')
    .filter(x => x.startsWith('100')).map(x => [x.slice(x.indexOf('\t') + 1), x.split(/[ \t]/)[2]]))
  return ids
}

/** Are these the bytes of the file with this id, Windows line endings aside? @param {string} text as latin1 @param {string} id */
function isBlob(text, id) {
  return [text, text.replaceAll('\r\n', '\n')].some(x => {
    const bytes = Buffer.from(x, 'latin1')
    return createHash(id.length === SHA256_LENGTH ? 'sha256' : 'sha1').update(`blob ${bytes.length}\0`).update(bytes).digest('hex') === id
  })
}

/** @param {string} text of a key or a value @param {string} pattern @returns {string[]} the parts of it, without their quotes */
const partsOf = (text, pattern) => (text.match(new RegExp(pattern, 'g')) ?? []).map(x => x.replace(/^(["'])(.*)\1$/, '$2'))
/** @param {string} key */
const pathOf = key => partsOf(key, String.raw`[\w-]+|${STRING}`)

/**
 * Is this setting known to name no file or program? What isn't known isn't harmless.
 * @param {string[]} path of the setting, its tables included @param {string[]} values @param {string} name of the file
 */
function isHarmless([first, ...rest], values, name) {
  const all = (/** @type {RegExp} */ pattern) => values.every(x => pattern.test(x))
  if (first === 'tools' && rest.length > 0 && TOOL.test(rest[0])) {
    const [, option, ...more] = rest
    return more.length === 0 && (TOOL_OPTIONS.includes(option) ? all(WORD) : (option === undefined || option === 'version') && all(VERSION))
  }
  if (first === 'settings') {
    return SETTINGS.includes(rest.join('.')) && all(WORD)
  }
  if (name.startsWith('.prototools')) {
    return rest.length === 0 && TOOL.test(first) && all(VERSION)
  }
  // The names of environments, whose files are compared as well.
  if (first === 'env' && /^\.?miserc\./.test(name)) {
    return rest.length === 0 && all(WORD)
  }
  return first === 'min_version' && ['', 'hard', 'soft'].includes(rest.join('.')) && all(VERSION)
}

/**
 * The first line of a TOML file that isn't known to be harmless, counted from 1, or 0. No TOML
 * parser: a line it can't read counts, so a mistake here refuses a file and lets nothing through.
 * @param {string[]} lines @param {string} name
 */
function firstOddTomlLine(lines, name) {
  /** @type {string[]} */
  let table = []
  for (let i = 0; i < lines.length; i++) {
    const at = i + 1
    const read = () => lines[i].replace(/("[^"]*"|'[^']*')|#.*/g, (all, string) => string ?? '').trim()
    let line = read()
    // A task runs only when somebody asks for it by name. Its text can be anything, but any line
    // that could be the header of the next table is read as one.
    if (table[0] === 'tasks' && !/^\s*\[.*\]\s*(#.*)?$/.test(lines[i])) {
      continue
    }
    if (line === '') {
      continue
    }
    if (line.startsWith('[')) {
      table = pathOf(HEADER.exec(line)?.[1] ?? '')
      if (!['tools', 'settings', 'tasks'].includes(table[0])) {
        return at
      }
      continue
    }
    // An array may go on over the next lines.
    while (/=\s*\[[^\]]*$/.test(line) && i + 1 < lines.length) {
      i++
      line += ` ${read()}`
    }
    const inline = INLINE_TABLE.exec(line)
    const pairs = inline ? [...(inline[2] ?? '').matchAll(new RegExp(PAIR, 'g'))] : [ASSIGNMENT.exec(line)]
    const above = inline ? [...table, ...pathOf(inline[1])] : table
    if (!pairs.every(x => x && isHarmless([...above, ...pathOf(x[1])], partsOf(x[2], ITEM), name))) {
      return at
    }
  }
  return 0
}

/**
 * Where a file that chooses node or npm may name another file, or a program: the line, counted
 * from 1, or 0 when it can't.
 * @param {string} path from the folder it is read in @param {string} text
 */
function lineNamingAFile(path, text) {
  const name = plain(basename(path))
  const inMise = /^(\.config\/)?\.?(mise|rtx)\//.test(path)
  const lines = text.split('\n')
  const firstOdd = (/** @type {(line: string) => boolean} */ isPlain) => 1 + lines.findIndex(x => !isPlain(x.replace(/(^|\s)#.*/, '').trim()))
  // The tasks in a folder of mise's run only by name.
  if (inMise && /^(\.config\/)?\.?(mise|rtx)\/tasks\//.test(path)) {
    return 0
  }
  // TOML takes no carriage return but before a line feed, and other tools may take it for one.
  if (lines.some(x => x.includes('\r'))) {
    return 1 + lines.findIndex(x => x.includes('\r'))
  }
  if (/\.lock$|^\.protolock(\..+)?$/.test(name) || (inMise && path.includes('/locks/'))) {
    return firstOdd(x => !/\\|\b(file|path):|url\w*["']?\s*=(?!\s*["']https:\/\/)/i.test(x))
  }
  if (name === '.tool-versions') {
    return firstOdd(x => x === '' || x.split(/\s+/).every((word, i) => (i === 0 ? TOOL : VERSION).test(word)))
  }
  if (name === '.nvmrc' || name === '.node-version') {
    return firstOdd(x => x === '' || VERSION.test(x))
  }
  if (name === '.corepack.env') {
    return firstOdd(x => (x.match(/COREPACK_\w*/g) ?? []).every(y => COREPACK_SETTINGS.test(y)))
  }
  // Nothing reads any other file in these folders by itself, such as a README.
  return name.endsWith('.toml') || name.startsWith('.prototools') ? firstOddTomlLine(lines, name) : 0
}

/** @param {string} top the top of the checkout that holds the folder @param {string} folder */
function checkChoosers(top, folder) {
  for (const file of choosersIn(folder)) {
    if (kindOf(file) !== 'file') {
      problems.push(`${named(file)} is a link or something else than a file, and may choose which node or npm runs`)
      continue
    }
    // The bytes on disk: git can be told to ignore a change.
    const text = readFileSync(file, 'latin1')
    const id = committed().get(relative(top, file).replaceAll('\\', '/'))
    if (id === undefined || !isBlob(text, id)) {
      problems.push(`${named(file)} isn't the default branch's, and may choose which node or npm runs`)
      continue
    }
    // At <commit> itself, the files it names are <commit>'s as well.
    const line = top === checkout && atCommit ? 0 : lineNamingAFile(relative(folder, file).replaceAll('\\', '/'), text.replaceAll('\r\n', '\n'))
    if (line > 0) {
      problems.push(`${named(file)} may choose which node or npm runs, and may name other files (line ${line} isn't a plain version or a known setting), which aren't compared with the default branch's`)
    }
  }
}

/** The files of <commit> that choose node or npm, at its top, and aren't in the checkout. */
function checkMissingChoosers() {
  for (const path of committed().keys()) {
    const [first, second] = path.split('/')
    if (isChooser(first, second) && kindOf(join(checkout, path)) === 'absent') {
      problems.push(`${shown(path)} is on the default branch, and not here, and may choose which node or npm runs`)
    }
  }
}

/** @typedef {{ [name: string]: unknown }} Manifest */

/** A folder's package.json: undefined when there is none. @param {string} folder @returns {Manifest | undefined} */
function manifestIn(folder) {
  const file = join(folder, 'package.json')
  if (kindOf(file) === 'absent') {
    return undefined
  }
  let text
  try {
    text = readFileSync(file, 'utf8')
  } catch {
    problems.push(`${named(file)} can't be read, so it isn't known what npm would do with it`)
    return {}
  }
  try {
    return JSON.parse(text.replace(/^\ufeff/, '')) ?? {}
  } catch {
    // npm passes over one it can't parse; another version may not.
    return text.includes('workspaces') ? { workspaces: true } : {}
  }
}

/** What a package.json has at `name.name`: undefined for what tools take as nothing. @param {Manifest | undefined} manifest @param {string} path */
const settingOf = (manifest, path) => path.split('.').reduce((/** @type {any} */ x, name) => x?.[name], manifest) || undefined

/** The tool a packageManager or a part of devEngines names. @param {any} setting */
const toolIn = setting => (typeof setting === 'string' ? setting.split('@')[0] : setting?.name)

/** Does the checkout's own setting keep tools from looking further up for this one? @param {string} choice @param {any} own @param {any} above */
function settles(choice, own, above) {
  if (own === undefined || /^(engines|volta)\./.test(choice)) {
    return own !== undefined
  }
  return ['node', 'npm', toolIn(above)].filter(x => x !== undefined).includes(toolIn(own)) && (typeof own === 'string' || Boolean(own.version))
}

/** What the package.json above chooses that the checkout's doesn't. @param {Manifest | undefined} above @param {Manifest | undefined} own */
function choicesAbove(above, own) {
  return CHOICES.filter(x => {
    // Corepack goes on upwards until a package.json has `packageManager`, and the last one counts.
    const settledBy = x === 'devEngines.packageManager' ? 'packageManager' : x
    const value = settingOf(above, x)
    return value !== undefined && !settles(x, settingOf(own, settledBy), value) && JSON.stringify(value) !== JSON.stringify(settingOf(own, x))
  })
}

/**
 * Could a disk take this part of a path for that name? Windows also gives a long name a short one,
 * NODE_M~1. sdd's sameOnSomeDisk, in sdd-config.mjs, asks the same with fewer spellings.
 * @param {string} part @param {string} name
 */
function mayBe(part, name) {
  const isShort = /^[^.]{1,6}~\d+(\.|$)/.test(part) && part[0].toLowerCase() === name.replace(/^\.+/, '')[0]?.toLowerCase()
  return isShort || plain(part) === plain(name)
}

/** Does a branch decide what this folder holds? Not where a bare repository only has its worktrees beside it. @param {string} folder */
const hasFiles = folder => git(folder, ['rev-parse', '--is-inside-work-tree']).toString().trim() === 'true' || trackedIn(folder).some(x => x !== '')

/** Does a path of the index lie in this folder's node_modules? @param {string[]} tracked @param {string} folder from the top of that checkout */
function hasNodeModules(tracked, folder) {
  const wanted = [...folder.split(/[\\/]/).filter(x => x !== ''), 'node_modules']
  return tracked.some(x => {
    const parts = x.split('/')
    return parts.length >= wanted.length && wanted.every((name, i) => mayBe(parts[i], name))
  })
}

/** The paths in the index of the checkout at this folder. @param {string} folder */
const trackedIn = folder => git(folder, ['ls-files', '-z']).toString().split('\0')

function check() {
  const repository = repositoryOf(checkout)
  const own = manifestIn(checkout)
  checkChoosers(checkout, checkout)
  if (!atCommit) {
    checkMissingChoosers()
    if (settingOf(own, 'volta.extends') !== undefined) {
      problems.push("package.json may choose which node or npm runs, and may name other files (volta.extends), which aren't compared with the default branch's")
    }
  }
  /** @type {{ inside: string, manifest: Manifest | undefined, isRepository: boolean }[]} */
  let pending = []
  for (let folder = dirname(checkout), last = checkout; folder !== last; last = folder, folder = dirname(folder)) {
    const manifest = manifestIn(folder)
    if (manifest?.workspaces !== undefined) {
      problems.push(`${named(join(folder, 'package.json'))} has workspaces, so npm may use that folder's package.json, lock file and .npmrc here, and empty its node_modules`)
    }
    if (own === undefined && (manifest !== undefined || kindOf(join(folder, 'node_modules')) !== 'absent')) {
      problems.push(`${named(folder)} may be the folder npm uses, since this checkout has no package.json, and npm would empty its node_modules`)
    }
    let isRepository = false
    let isOurs = false
    try {
      const hasGit = kindOf(join(folder, '.git')) !== 'absent'
      isOurs = hasGit && repositoryOf(folder) === repository && hasFiles(folder)
      isRepository = hasGit
    } catch (error) {
      problems.push(`${named(folder)} holds a repository that git can't read, and it may be this one's (${reasonOf(error)})`)
    }
    pending.push({ inside: folder, manifest, isRepository })
    if (!isOurs) {
      continue
    }
    // From the inside out: a folder is in its own repository, if it is one, and in those after it.
    const repositories = pending.map(x => ({ top: x.inside, tracked: x.isRepository ? trackedIn(x.inside) : [] }))
    for (const [i, { inside, manifest: fields }] of pending.entries()) {
      for (const choice of choicesAbove(fields, own)) {
        problems.push(`${named(join(inside, 'package.json'))} has ${choice}, which may choose which node or npm runs`)
      }
      if (repositories.slice(i).some(x => hasNodeModules(x.tracked, relative(x.top, inside)))) {
        problems.push(`${named(join(inside, 'node_modules'))} is committed to that folder's branch, and npm or node may run what it holds`)
      }
      checkChoosers(folder, inside)
    }
    pending = []
  }
}

try {
  if (given === undefined || commit === undefined || !(atCommit || mode === undefined)) {
    throw new Error('usage: node check-above.mjs <checkout> <commit> [--at-commit]')
  }
  check()
} catch (error) {
  if (problems.length === 0) {
    console.error(`check-above: ${reasonOf(error)}`)
    process.exit(COULD_NOT_CHECK)
  }
  // What was found stands, whatever the rest would have said.
  problems.unshift(`the check stopped before its end, so there may be more than this: ${reasonOf(error)}`)
}
console.log(problems.length === 0 ? 'ok' : problems.join('\n'))
process.exitCode = problems.length === 0 ? 0 : PROBLEMS_FOUND
