// Part of start-work.sh --sdd-setup. Runs from the installed plugin, and runs nothing from the
// checkout it checks.
//
//   node check-above.mjs <checkout> <commit>
//
// A worktree is inside the main checkout, whose branch can be anything. Could a folder above
// <checkout> change what its setup (npm ci, then the installed OpenSpec) runs? <commit> is the
// default branch's tip, which the checkout is at. In every folder above:
//   - a package.json with `workspaces`: npm may then use that folder's package.json, lock file
//     and .npmrc. Any list counts, also one that doesn't match the checkout;
//   - when the checkout has no package.json, a package.json or node_modules: npm uses that folder.
// In the folders of this repository's own checkouts only, since one further up is the user's own
// (that includes a repository around this one, whose branch isn't checked):
//   - `packageManager` or `devEngines` in a package.json, unless the checkout sets its own:
//     Corepack and mise look for them upwards;
//   - a committed node_modules: npm puts its .bin on PATH for install scripts, and Node looks for
//     missing modules there;
//   - a file with which a version manager, or Corepack, chooses node or npm, unless it is
//     <commit>'s and names no other file. In the checkout itself too, where git status doesn't
//     show an ignored one; there it may name others, which are <commit>'s as well.
//
// With no problem it prints `ok` and exits 0. Else it prints a line for each and exits 20. When it
// can't check, it says why on stderr and exits 3; Node itself exits 1 when it breaks off.
//
// Names come from an unreviewed branch and end up in a note that an agent repeats, so anything in
// them but plain path characters is printed as `?`.
import { spawnSync } from 'node:child_process'
import { lstatSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { dirname, join, relative, resolve } from 'node:path'

const PROBLEMS_FOUND = 20
const COULD_NOT_CHECK = 3
const MAX_GIT_BYTES = 64 * 1024 * 1024
/** What asdf, mise (rtx before), proto, nodenv, Volta and Corepack read, at the top of a folder. */
const CHOOSERS = /^(\.tool-versions|\.?mise(\..+)?\.(toml|lock)|\.?mise|\.miserc(\..+)?\.toml|\.rtx(\..+)?\.toml|\.rtx|\.node-version|\.nvmrc|\.prototools(\..+)?|\.protolock|\.volta|\.corepack\.env)$/i
/** The same in a folder's .config/. */
const CHOOSERS_IN_CONFIG = /^(mise(\..+)?\.(toml|lock)|mise|miserc(\..+)?\.toml)$/i
/** A setting that names another file, or a program: `path:` tools, _.path, _.source, _.file, exec(). */
const NAMES_A_FILE = /path|source|file|exec|include/i

const [given, commit] = process.argv.slice(2)
const checkout = resolve(given ?? '')
/** @type {string[]} */
const problems = []

/** @param {string} path */
const shown = path => path.replaceAll('\\', '/').replace(/[^\w./:~+@-]/g, '?')

/** Runs git from this process's own folder: Windows looks for a program in the current one first. @param {string} folder @param {string[]} args */
function git(folder, args) {
  const { status, stdout, stderr, error } = spawnSync('git', ['-C', folder, ...args], { maxBuffer: MAX_GIT_BYTES, stdio: ['ignore', 'pipe', 'pipe'] })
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
  const entry = git(checkout, ['ls-tree', '-z', '--full-tree', commit, '--', path]).toString()
  return entry === '' ? undefined : git(checkout, ['cat-file', 'blob', entry.split(/[ \t]/)[2]]).toString('latin1')
}

/** @param {string} top the top of the checkout that holds the folder @param {string} folder */
function checkChoosers(top, folder) {
  for (const file of choosersIn(folder)) {
    // The bytes on disk, Windows line endings aside: git can be told to ignore a change.
    const text = kindOf(file) === 'file' ? readFileSync(file, 'latin1').replaceAll('\r\n', '\n') : undefined
    if (text === undefined || text !== committed(relative(top, file).replaceAll('\\', '/'))?.replaceAll('\r\n', '\n')) {
      problems.push(`${shown(file)} isn't the default branch's, and may choose which node or npm runs`)
    } else if (top !== checkout && NAMES_A_FILE.test(text)) {
      problems.push(`${shown(file)} may choose which node or npm runs, and may name other files, which aren't compared with the default branch's`)
    }
  }
}

/** A folder's package.json: undefined when there is none. @param {string} folder @returns {{ workspaces?: unknown, packageManager?: unknown, devEngines?: unknown } | undefined} */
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

function check() {
  const repository = repositoryOf(checkout)
  const own = manifestIn(checkout)
  checkChoosers(checkout, checkout)
  /** @type {string[]} */
  let pending = []
  for (let folder = dirname(checkout), last = checkout; folder !== last; last = folder, folder = dirname(folder)) {
    const manifest = manifestIn(folder)
    if (manifest?.workspaces !== undefined) {
      problems.push(`${shown(join(folder, 'package.json'))} has workspaces, so npm may use that folder's package.json, lock file and .npmrc here, and empty its node_modules`)
    }
    if (own === undefined && (manifest !== undefined || kindOf(join(folder, 'node_modules')) !== 'absent')) {
      problems.push(`this checkout has no package.json, so npm may use ${shown(folder)} and empty its node_modules`)
    }
    pending.push(folder)
    if (kindOf(join(folder, '.git')) === 'absent' || repositoryOf(folder) !== repository) {
      continue
    }
    for (const inside of pending) {
      const fields = inside === folder ? manifest : manifestIn(inside)
      for (const field of ['packageManager', 'devEngines']) {
        if (fields?.[field] !== undefined && own?.[field] === undefined) {
          problems.push(`${shown(join(inside, 'package.json'))} has ${field}, which may choose which node or npm runs`)
        }
      }
      if (git(inside, ['ls-files', '-z', '--', ':(icase)node_modules']).length > 0) {
        problems.push(`${shown(join(inside, 'node_modules'))} is committed to that folder's branch, and npm or node may run what it holds`)
      }
      checkChoosers(folder, inside)
    }
    pending = []
  }
}

try {
  if (given === undefined || commit === undefined) {
    throw new Error('usage: node check-above.mjs <checkout> <commit>')
  }
  check()
} catch (error) {
  console.error(`check-above: ${error instanceof Error ? error.message : error}`)
  process.exit(COULD_NOT_CHECK)
}
console.log(problems.length === 0 ? 'ok' : [...new Set(problems)].join('\n'))
process.exitCode = problems.length === 0 ? 0 : PROBLEMS_FOUND
