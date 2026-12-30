// Runs from an installed plugin, and runs nothing from the checkout it checks. The start-work and
// sdd plugins each ship this file, byte for byte the same (test_check-above.mjs compares them):
// start-work.sh --sdd-setup and sdd-setup-check.mjs run it.
//
//   node check-above.mjs <checkout> <commit> [--not-at-commit]
//
// A worktree is inside the main checkout, whose branch can be anything. Could a folder above
// <checkout> change what its setup (npm ci, then the installed OpenSpec) runs? <commit> is the
// default branch's tip. The checkout is at it, with no changes, unless --not-at-commit says that
// it may be another branch. In every folder above:
//   - a package.json with `workspaces`: npm may then use that folder's package.json, lock file
//     and .npmrc. Any list counts, also one that doesn't match the checkout;
//   - when the checkout has no package.json, a package.json or node_modules: npm uses that folder;
//   - a repository git can't read: it may be this one's.
// In the folders of this repository's own checkouts only, since one further up is the user's own
// (that includes a repository around this one, whose branch isn't checked):
//   - a package.json that names a node or an npm (CHOICES) where the checkout's names none, or
//     Corepack would pass over it: Corepack, mise, proto and fnm look upwards;
//   - a committed node_modules, in any spelling a disk may take for it: npm puts its .bin on PATH
//     for install scripts, and Node looks for missing modules there. A repository in between,
//     such as a submodule that branch adds, counts as well;
//   - a file with which a version manager, or Corepack, chooses node or npm, unless it is
//     <commit>'s and holds nothing that may name another file.
// The checkout's own files of that last kind are compared, too: git status doesn't show an ignored
// one. With --not-at-commit they can't name another file either, nor be missing.
//
// With no problem it prints `ok` and exits 0. Else it prints a line for each and exits 20. When it
// can't check, it says why on stderr and exits 3; Node itself exits 1 when it breaks off.
//
// Names come from an unreviewed branch and end up in a note that an agent repeats, so anything in
// them but plain path characters is printed as `?`.
import { spawnSync } from 'node:child_process'
import { lstatSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { basename, dirname, join, relative, resolve } from 'node:path'

const PROBLEMS_FOUND = 20
const COULD_NOT_CHECK = 3
const MAX_GIT_BYTES = 256 * 1024 * 1024
const MAX_GIT_MS = 120_000
const MAX_REASON = 200
/** What asdf, mise (rtx before), proto, nodenv, Volta and Corepack read, at the top of a folder. */
const CHOOSERS = /^(\.tool-versions|\.?mise(\..+)?\.(toml|lock)|\.?mise|\.miserc(\..+)?\.toml|\.rtx(\..+)?\.toml|\.rtx|\.node-version|\.nvmrc|\.prototools(\..+)?|\.protolock(\..+)?|\.volta|\.corepack\.env)$/i
/** The same in a folder's .config/. */
const CHOOSERS_IN_CONFIG = /^(mise(\..+)?\.(toml|lock)|mise|miserc(\..+)?\.toml)$/i
/** Where a package.json names a node or an npm, or a file that does. */
const CHOICES = ['packageManager', 'devEngines.packageManager', 'devEngines.runtime', 'engines.node', 'engines.npm', 'volta.node', 'volta.npm', 'volta.extends']

/** A version, not a path: `path:` is the one prefix that names a folder. */
const VERSION = /^((latest|lts|ref|tag|branch|rev|prefix|sub-\d+):)?(?!~\/)[\w^~<>=*][\w.+*@/^~<>= |-]*$/i
/** A value of a setting: no slash, and no dot in front. */
const PLAIN = /^(\w[\w.:, -]*|https:\/\/\S+)?$/
/** A setting that holds a file, a folder or a program, whatever its value looks like. */
const NAMES_A_FILE = /file|path|dir|shell|args|script|config|venv/i
const NAMES_NO_FILE = /^(idiomatic|legacy)_version_file(_(en|dis)able_tools)?$/
const TOOL_KEY = /^("[^"]+"|'[^']+'|[\w@:/-]+)$/
/** Any other, such as COREPACK_HOME, can be a path. */
const COREPACK_SETTINGS = /^COREPACK_(ENABLE_\w+|DEFAULT_TO_LATEST|INTEGRITY_KEYS|NPM_(REGISTRY|TOKEN|USERNAME|PASSWORD))$/

const [given, commit, mode] = process.argv.slice(2)
const checkout = resolve(given ?? '')
const atCommit = mode === undefined
/** @type {string[]} */
const problems = []

/** @param {string} path */
const shown = path => path.replaceAll('\\', '/').replace(/[^\w./:~+@-]/g, '?')

/** Runs git from this process's own folder: Windows looks for a program in the current one first. @param {string} folder @param {string[]} args */
function git(folder, args) {
  const { status, stdout, stderr, error } = spawnSync('git', ['-c', 'core.fsmonitor=false', '-C', folder, ...args], { maxBuffer: MAX_GIT_BYTES, timeout: MAX_GIT_MS, stdio: ['ignore', 'pipe', 'pipe'] })
  if (error || status !== 0) {
    throw new Error(`git ${args[0]} failed in ${shown(folder)}: ${error?.message ?? stderr.toString().trim()}`)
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

/** @param {string} folder */
function choosersIn(folder) {
  const names = readdirSync(folder)
  const config = names.filter(x => /^\.config$/i.test(x)).map(x => join(folder, x)).filter(x => statSync(x, { throwIfNoEntry: false })?.isDirectory())
  return [
    ...names.filter(x => CHOOSERS.test(x)).map(x => join(folder, x)),
    ...config.flatMap(x => readdirSync(x).filter(y => CHOOSERS_IN_CONFIG.test(y)).map(y => join(x, y))),
  ].flatMap(filesUnder)
}

/** The bytes <commit> holds at this path, or undefined. @param {string} path */
function committed(path) {
  const entry = git(checkout, ['ls-tree', '-z', '--full-tree', '--end-of-options', commit, '--', path]).toString()
  return entry === '' ? undefined : git(checkout, ['cat-file', 'blob', '--end-of-options', entry.split(/[ \t]/)[2]]).toString('latin1')
}

/**
 * Does this line of a TOML file only name versions, or set what can't be a file? `table` is the
 * one it is in, '' above the first. No TOML parser: what isn't recognized isn't plain.
 * @param {string} line without its comment @param {string} table @param {boolean} isProto
 */
function isPlainToml(line, table, isProto) {
  const [, key, value] = /^\s*([^=[\]{},]+?)\s*=\s*(.*)$/.exec(line) ?? [undefined, undefined, line]
  const strings = [...value.matchAll(/"([^"\\]*)"|'([^']*)'/g)].map(x => x[1] ?? x[2])
  const rest = value.replace(/"[^"\\]*"|'[^']*'/g, '')
  const inSettings = /^settings(\.|$)/.test(table) || (table === '' && !isProto)
  if (inSettings) {
    const name = key ?? ''
    // `env.X = "y"` above the first table is in the table env.
    if (table === '' && /["'.]/.test(name) && !name.startsWith('settings.')) {
      return false
    }
    return (NAMES_NO_FILE.test(name) || !NAMES_A_FILE.test(`${table}.${name}`))
      && strings.every(x => PLAIN.test(x)) && /^[\s[\],]*(true|false|[\d_.]+)?[\s[\],]*$/.test(rest)
  }
  return (table === 'tools' || table === '') && (key === undefined || TOOL_KEY.test(key))
    && strings.every(x => VERSION.test(x)) && /^([\s[\],]*|\{\s*version\s*=\s*\})$/.test(rest)
}

/** The first line of a TOML file that isn't plain, counted from 1, or 0. @param {string[]} lines @param {boolean} isProto */
function firstOddTomlLine(lines, isProto) {
  let table = ''
  return 1 + lines.findIndex(x => {
    const line = x.replace(/("[^"]*"|'[^']*')|#.*/g, (all, string) => string ?? '').trim()
    const header = /^\[+\s*([^[\]]+?)\s*\]+$/.exec(line)?.[1]
    // Without a key, a line can be in an array that a line before it opened: `["22", "20"]`.
    if (header !== undefined && !/["',]/.test(header)) {
      table = header
      return !/^(tools|settings(\..+)?|tasks(\..+)?)$/.test(table)
    }
    // A task runs only when somebody asks for it by name.
    return line !== '' && !/^tasks(\.|$)/.test(table) && !isPlainToml(line, table, isProto)
  })
}

/**
 * Where a file that chooses node or npm may name another file, or a program: the line, counted
 * from 1, or 0 when it can't. Only what is known to be harmless is let through.
 * @param {string} file @param {string} text
 */
function lineNamingAFile(file, text) {
  const name = basename(file).toLowerCase()
  const lines = text.split('\n')
  const firstOdd = (/** @type {(line: string) => boolean} */ isPlain) => 1 + lines.findIndex(x => !isPlain(x.replace(/(^|\s)#.*/, '').trim()))
  // A file called mise is no settings file, and the tasks in a folder of mise's run only by name.
  if (/^\.?(mise|rtx|volta)$/.test(name) || /[\\/]\.?(mise|rtx)[\\/]tasks[\\/]/i.test(file)) {
    return 0
  }
  if (/\.lock$|^\.protolock(\..+)?$/.test(name)) {
    return firstOdd(x => !/\bfile:/i.test(x))
  }
  if (name === '.tool-versions') {
    return firstOdd(x => x === '' || x.split(/\s+/).every((word, i) => (i === 0 ? TOOL_KEY : VERSION).test(word)))
  }
  if (name === '.nvmrc' || name === '.node-version') {
    return firstOdd(x => x === '' || VERSION.test(x))
  }
  if (name === '.corepack.env') {
    return firstOdd(x => (x.match(/COREPACK_\w*/g) ?? []).every(y => COREPACK_SETTINGS.test(y)))
  }
  const isProto = name.startsWith('.prototools')
  return isProto || name.endsWith('.toml') ? firstOddTomlLine(lines, isProto) : 1
}

/** @param {string} top the top of the checkout that holds the folder @param {string} folder */
function checkChoosers(top, folder) {
  for (const file of choosersIn(folder)) {
    // The bytes on disk, Windows line endings aside: git can be told to ignore a change.
    const text = kindOf(file) === 'file' ? readFileSync(file, 'latin1').replaceAll('\r\n', '\n') : undefined
    if (text === undefined || text !== committed(relative(top, file).replaceAll('\\', '/'))?.replaceAll('\r\n', '\n')) {
      problems.push(`${shown(file)} isn't the default branch's, and may choose which node or npm runs`)
      continue
    }
    // At <commit> itself, the files it names are <commit>'s as well.
    const line = top === checkout && atCommit ? 0 : lineNamingAFile(file, text)
    if (line > 0) {
      problems.push(`${shown(file)} may choose which node or npm runs, and may name other files (line ${line}), which aren't compared with the default branch's`)
    }
  }
}

/** The files of <commit> that choose node or npm, at its top, and aren't in the checkout. */
function checkMissingChoosers() {
  const isChooser = (/** @type {string} */ path) => {
    const [first, second] = path.split('/')
    return CHOOSERS.test(first) || (/^\.config$/i.test(first) && CHOOSERS_IN_CONFIG.test(second ?? ''))
  }
  for (const path of git(checkout, ['ls-tree', '-r', '-z', '--name-only', '--full-tree', '--end-of-options', commit]).toString().split('\0').filter(isChooser)) {
    if (kindOf(join(checkout, path)) === 'absent') {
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
    problems.push(`${shown(file)} can't be read, so it isn't known whether npm would use that folder`)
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

/** What the package.json above chooses that the checkout's doesn't. @param {Manifest | undefined} above @param {Manifest | undefined} own */
function choicesAbove(above, own) {
  return CHOICES.filter(x => {
    // Corepack goes on upwards until a package.json has `packageManager`, and the last one counts.
    const settledBy = x === 'devEngines.packageManager' ? 'packageManager' : x
    const value = settingOf(above, x)
    return value !== undefined && settingOf(own, settledBy) === undefined && JSON.stringify(value) !== JSON.stringify(settingOf(own, x))
  })
}

/**
 * Could a disk take this part of a path for that name? One may ignore case, macOS some more
 * characters, and Windows dots at the end; and Windows gives a long name a short one, NODE_M~1.
 * @param {string} part @param {string} name
 */
function mayBe(part, name) {
  const plain = (/** @type {string} */ x) => x.normalize('NFC').replaceAll('\u017f', 's').replaceAll('\u212a', 'k')
    .replace(/[\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]/g, '').toLowerCase().replace(/[. ]+$/, '')
  const isShort = /^[^.]{1,6}~\d+(\.|$)/.test(part) && part[0].toLowerCase() === name.replace(/^\.+/, '')[0]?.toLowerCase()
  return isShort || plain(part) === plain(name)
}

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
      problems.push(`${shown(join(checkout, 'package.json'))} has volta.extends, which names another file, and that isn't compared with the default branch's`)
    }
  }
  /** @type {{ inside: string, manifest: Manifest | undefined, isRepository: boolean }[]} */
  let pending = []
  for (let folder = dirname(checkout), last = checkout; folder !== last; last = folder, folder = dirname(folder)) {
    const manifest = manifestIn(folder)
    if (manifest?.workspaces !== undefined) {
      problems.push(`${shown(join(folder, 'package.json'))} has workspaces, so npm may use that folder's package.json, lock file and .npmrc here, and empty its node_modules`)
    }
    if (own === undefined && (manifest !== undefined || kindOf(join(folder, 'node_modules')) !== 'absent')) {
      problems.push(`this checkout has no package.json, so npm may use ${shown(folder)} and empty its node_modules`)
    }
    let isRepository = false
    let isOurs = false
    try {
      const hasGit = kindOf(join(folder, '.git')) !== 'absent'
      isOurs = hasGit && repositoryOf(folder) === repository
      isRepository = hasGit
    } catch (error) {
      const reason = String(error?.message ?? error).replace(/[^\x20-\x7e]|`/g, ' ').slice(0, MAX_REASON)
      problems.push(`${shown(folder)} holds a repository that git can't read, and it may be this one's (${reason})`)
    }
    pending.push({ inside: folder, manifest, isRepository })
    if (!isOurs) {
      continue
    }
    // From the inside out: a folder is in its own repository, if it is one, and in those after it.
    const repositories = pending.map(x => ({ top: x.inside, tracked: x.isRepository ? trackedIn(x.inside) : [] }))
    for (const [i, { inside, manifest: fields }] of pending.entries()) {
      for (const choice of choicesAbove(fields, own)) {
        problems.push(`${shown(join(inside, 'package.json'))} has ${choice}, which may choose which node or npm runs`)
      }
      if (repositories.slice(i).some(x => hasNodeModules(x.tracked, relative(x.top, inside)))) {
        problems.push(`${shown(join(inside, 'node_modules'))} is committed to that folder's branch, and npm or node may run what it holds`)
      }
      checkChoosers(folder, inside)
    }
    pending = []
  }
}

try {
  if (given === undefined || commit === undefined || !(atCommit || mode === '--not-at-commit')) {
    throw new Error('usage: node check-above.mjs <checkout> <commit> [--not-at-commit]')
  }
  check()
} catch (error) {
  console.error(`check-above: ${error instanceof Error ? error.message : error}`)
  process.exit(COULD_NOT_CHECK)
}
console.log(problems.length === 0 ? 'ok' : [...new Set(problems)].join('\n'))
process.exitCode = problems.length === 0 ? 0 : PROBLEMS_FOUND
