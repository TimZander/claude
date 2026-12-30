// Part of the sdd plugin's sdd-setup.sh. Runs from the installed plugin, and runs nothing from
// the checkout it checks.
//
//   node sdd-setup-check.mjs <checkout> <commit>
//
// Would setting up <checkout> run only what <commit>, the default branch, holds? It compares what
// decides that, as it is on disk (git can be told to ignore a change, and npm and Node read the disk):
//   - package.json, package-lock.json, npm-shrinkwrap.json, .npmrc and yarn.lock (npm fills gaps in
//     its own lock from it): the same, or absent from both;
//   - scripts/sdd/: the same files, and no others, ignored ones included;
//   - the files that tell a version manager which node to run (.tool-versions, mise.toml and so
//     on), or corepack where to get npm (.corepack.env), here and, for a worktree inside another
//     checkout of the repository, above it. One that may name other files is refused, though it is
//     <commit>'s: those aren't compared.
// A file is the same when its bytes are <commit>'s, or are once Windows line endings are undone;
// a shell script's must be exactly <commit>'s, since bash can read a carriage return as text.
// It also refuses what could bring other code in, or send what setup writes elsewhere:
//   - node_modules in the branch, or a link in its place (`npm ci` would empty the link's target);
//   - a symlink or submodule in the branch that isn't the same in <commit>;
//   - a lock file, though it is <commit>'s, that installs a folder or a file of the repository:
//     those aren't compared, and nor are the package.json files that `workspaces` names;
//   - an .npmrc, though it is <commit>'s, that names a file of the repository;
//   - a package.json with `workspaces` in a folder above: npm then takes that folder's lock file
//     and .npmrc in place of this checkout's;
//   - in the folders of another checkout of the repository above: a committed node_modules (npm puts
//     its .bin on PATH, and Node looks for modules there), and a package.json with `packageManager`
//     or `devEngines`, unless this checkout's sets its own (corepack and mise look for them upwards);
//   - a folder above whose repository git can't read, since it may be this one's;
//   - a committed file where OpenSpec's skills and commands are generated, unless <commit> has it.
// It can't see what an earlier checkout of a branch wrote into node_modules: sdd-setup.sh always
// installs afresh.
//
// With no problem it prints `same` and exits 0. Else it prints a `- ` line for each and exits 20,
// or, if it couldn't check, one with the reason and exits 3. Node itself exits 1 when it breaks off.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { lstatSync, readFileSync, readdirSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, isAbsolute, join, relative, resolve } from 'node:path'
import { cleanEnv, gitFromPathOnly } from '../template/scripts/sdd/sdd-archive.mjs'
import { isSpecialMode, tracksNodeModules, treeEntries } from '../template/scripts/sdd/sdd-config.mjs'

const LOCKS = ['package-lock.json', 'npm-shrinkwrap.json']
const FILES = ['package.json', ...LOCKS, '.npmrc', 'yarn.lock']
const SCRIPTS = 'scripts/sdd'
const SETUP = `${SCRIPTS}/setup.sh`
const MAX_FILE_BYTES = 16 * 1024 * 1024
const MAX_GIT_BYTES = 256 * 1024 * 1024
const MAX_GIT_MS = 120_000
const MAX_SHOWN = 10
const PROBLEMS_FOUND = 20
const COULD_NOT_CHECK = 3
/**
 * What asdf, mise (rtx before), proto, nodenv and Volta read to choose a node, and corepack an npm,
 * at the top of a folder. start-work's check-above.mjs has the same list.
 */
const NODE_CHOOSERS = /^(\.corepack\.env|\.tool-versions|\.?mise(\..+)?\.(toml|lock)|\.?mise|\.miserc(\..+)?\.toml|\.rtx(\..+)?\.toml|\.rtx|\.node-version|\.nvmrc|\.prototools(\..+)?|\.protolock|\.volta)$/i
/** The same in a folder's .config/. */
const NODE_CHOOSERS_IN_CONFIG = /^(mise(\..+)?\.(toml|lock)|mise|miserc(\..+)?\.toml)$/i
/** A setting in one of them that names another file, or a program: `path:` tools, _.path, _.source, _.file, exec(). */
const NAMES_A_FILE = /path|source|file|exec|include/i
/** Where OpenSpec generates its skills and commands, for any tool. */
const GENERATED = /(^|\/)(skills\/openspec-[^/]*|(commands|prompts)\/(opsx|openspec)[^/]*)(\/|$)/i
/** npm settings that hold a path, and those that hold a program: a path only with a slash in it. */
const NPM_PATHS = ['cache', 'cafile', 'certfile', 'globalconfig', 'init-module', 'init.module', 'keyfile', 'local-prefix', 'logs-dir', 'prefix', 'tmp', 'userconfig']
/** Node options that can't load a file. Any other in node-options is refused. */
const HARMLESS_NODE_OPTION = /^--(max-(old|semi)-space-size|stack-trace-limit|dns-result-order|(no-)?(warnings|deprecation)|trace-(warnings|deprecation)|use-(system|openssl|bundled)-ca)(=[\w-]+)?$/
const NPM_PROGRAMS = ['editor', 'git', 'python', 'script-shell', 'shell', 'viewer']
const SHA256_LENGTH = 64

const [root, commit] = process.argv.slice(2)
/** @type {string[]} */
const problems = []

/** A name from the checkout, safe in a line of output. @param {string} name */
const shown = name => name.replace(/[^\x20-\x7e]/g, '?').replaceAll('`', '?')

/** A path above the checkout, the same on Windows as elsewhere. @param {string} path */
const shownAbove = path => shown(path.replaceAll('\\', '/'))

/** @param {string[]} args */
function git(args) {
  const { status, stdout, stderr, error } = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', '-c', 'credential.interactive=never', ...args], {
    // In a clone without its trees, git fetches them here: never without end.
    cwd: root, env: cleanEnv(), encoding: 'utf8', maxBuffer: MAX_GIT_BYTES, timeout: MAX_GIT_MS, stdio: ['ignore', 'pipe', 'pipe'],
  })
  if (error || status !== 0) {
    throw new Error(`git ${args.find(x => /^[a-z]+-/.test(x)) ?? ''} failed: ${error?.message ?? stderr.trim()}`)
  }
  return stdout
}

/** What is at this path itself, never through a link. @param {string} rel */
function kindOf(rel) {
  try {
    const stat = lstatSync(join(root, rel))
    if (stat.isDirectory()) {
      return 'folder'
    }
    return stat.isFile() && stat.size <= MAX_FILE_BYTES ? 'file' : 'other'
  } catch (error) {
    if (error?.code === 'ENOENT' || error?.code === 'ENOTDIR') {
      return 'absent'
    }
    throw error
  }
}

/** The id git gives a file with these bytes. @param {Buffer} bytes @param {string} like an id of the repository */
function blobId(bytes, like) {
  const hash = createHash(like.length === SHA256_LENGTH ? 'sha256' : 'sha1')
  return hash.update(`blob ${bytes.length}\0`).update(bytes).digest('hex')
}

/** @param {Buffer} bytes */
const withoutCr = bytes => Buffer.from(bytes.toString('latin1').replaceAll('\r\n', '\n'), 'latin1')

/** How a file here differs from the one with this id: '' when it doesn't. @param {string} rel @param {string} id */
function difference(rel, id) {
  const bytes = kindOf(rel) === 'file' ? readFileSync(join(root, rel)) : undefined
  if (bytes === undefined || (blobId(bytes, id) !== id && blobId(withoutCr(bytes), id) !== id)) {
    return "differs from the default branch's"
  }
  if (!rel.endsWith('.sh') || blobId(bytes, id) === id) {
    return ''
  }
  const how = "has Windows line endings here, and is otherwise the default branch's: "
  // Git doesn't write a file again when only the rule for its line endings changed.
  return git(['check-attr', 'eol', '--', rel]).trimEnd().endsWith(': lf')
    ? `${how}it is from before .gitattributes gave it Unix ones, so delete it and run \`git checkout -- ${shown(rel)}\``
    : `${how}the repository needs \`scripts/sdd/*.sh text eol=lf\` in .gitattributes, which /sdd:init adds`
}

/** Every path under a folder that isn't itself a folder. @param {string} rel @returns {string[]} */
function pathsUnder(rel) {
  return readdirSync(join(root, rel), { withFileTypes: true })
    .flatMap(x => (x.isDirectory() ? pathsUnder(`${rel}/${x.name}`) : [`${rel}/${x.name}`]))
}

/** @type {Map<string, string> | undefined} */
let ids
/** The id of each file <commit> holds, by path. */
function committed() {
  if (ids === undefined) {
    const lines = git(['ls-tree', '-r', '-z', '--full-tree', '--end-of-options', commit]).split('\0').filter(x => x !== '')
    ids = new Map(lines.map(x => [x.slice(x.indexOf('\t') + 1), x.split(/[ \t]/)[2]]))
  }
  return ids
}

/** The files that choose a node in this folder, as paths from the checkout. @param {string} folder '' or ending in / @returns {string[]} */
function nodeChoosers(folder) {
  const found = (/** @type {string} */ within, /** @type {RegExp} */ names) => (kindOf(within || '.') === 'folder'
    ? readdirSync(join(root, within), { withFileTypes: true }).filter(x => names.test(x.name))
      .flatMap(x => (x.isDirectory() ? pathsUnder(`${within}${x.name}`) : [`${within}${x.name}`]))
    : [])
  return [...found(folder, NODE_CHOOSERS), ...found(`${folder}.config/`, NODE_CHOOSERS_IN_CONFIG)]
}

/** @param {string} rel a file that chooses a node */
const namesAFile = rel => NAMES_A_FILE.test(readFileSync(join(root, rel), 'latin1'))

function checkFiles() {
  const inScripts = `${SCRIPTS}/`
  const choosers = (/** @type {string} */ x) => {
    const [top, second] = x.split('/')
    return NODE_CHOOSERS.test(top) || (top === '.config' && NODE_CHOOSERS_IN_CONFIG.test(second ?? ''))
  }
  const wanted = new Map([...committed()].filter(([x]) => FILES.includes(x) || x.startsWith(inScripts) || choosers(x)))
  if (!wanted.has(SETUP)) {
    problems.push(`the default branch has no ${SETUP}`)
    return
  }
  const onDisk = [...FILES.filter(x => kindOf(x) !== 'absent'), ...nodeChoosers('')]
  for (const folder of ['scripts', SCRIPTS]) {
    if (kindOf(folder) !== 'folder') {
      problems.push(`${folder} is not a plain folder here`)
      return
    }
  }
  onDisk.push(...pathsUnder(SCRIPTS))
  for (const path of [...new Set([...wanted.keys(), ...onDisk])].sort()) {
    const id = wanted.get(path)
    if (id === undefined) {
      problems.push(`${shown(path)} is not on the default branch`)
    } else if (!onDisk.includes(path)) {
      problems.push(`${shown(path)} is on the default branch, and not here`)
    } else {
      const how = difference(path, id)
      if (how !== '') {
        problems.push(`${shown(path)} ${how}`)
      } else if (choosers(path) && namesAFile(path)) {
        problems.push(`${shown(path)} may name other files, and those aren't compared`)
      }
    }
  }
}

function checkTree() {
  if (!['absent', 'folder'].includes(kindOf('node_modules'))) {
    problems.push('node_modules is a link or a file, not a folder')
  }
  const index = git(['ls-files', '--stage', '-z', '--full-name'])
  if (tracksNodeModules(index.replaceAll(/\/[^\0]*/g, ''))) {
    problems.push('node_modules is committed to this branch')
  }
  const theirs = git(['ls-tree', '-r', '-z', '--full-tree', '--end-of-options', commit]).split('\0')
  const known = new Set(theirs.map(x => x.replace(/^(\d+) \w+ (\w+)\t/, '$1 $2 0\t')))
  for (const entry of index.split('\0').filter(x => x !== '' && !known.has(x))) {
    const [[path, mode]] = treeEntries(entry)
    if (isSpecialMode(mode)) {
      problems.push(`${shown(path)} is a symlink or submodule that isn't the same on the default branch`)
    } else if (GENERATED.test(path)) {
      problems.push(`${shown(path)} is committed where OpenSpec's skills and commands are generated, and isn't the default branch's`)
    }
  }
}

/**
 * A package.json's settings: none when there is no such file, and `workspaces` when it isn't JSON
 * and may have some.
 * @param {string} folder @returns {{ workspaces?: unknown, packageManager?: unknown, devEngines?: unknown }}
 */
function manifestIn(folder) {
  const file = join(folder, 'package.json')
  if (!isThere(file)) {
    return {}
  }
  const text = readFileSync(file, 'utf8')
  try {
    return JSON.parse(text.replace(/^\ufeff/, '')) ?? {}
  } catch {
    return text.includes('workspaces') ? { workspaces: true } : {}
  }
}

/** @param {string} path */
const isThere = path => lstatSync(path, { throwIfNoEntry: false }) !== undefined

/** What npm, and a version manager, read in the folders above the checkout. */
function checkAbove() {
  const gitFolder = (/** @type {string} */ x) => resolve(x, git(['-C', x, 'rev-parse', '--git-common-dir']).trim())
  const isOurs = (/** @type {string} */ x) => {
    try {
      return relative(own, gitFolder(x)) === ''
    } catch {
      problems.push(`${shownAbove(x)}, above this checkout, holds a repository that git can't read, and it may be this one's`)
      return false
    }
  }
  const own = gitFolder(root)
  const ours = manifestIn(root)
  /** @type {string[]} */
  let passed = []
  for (let folder = dirname(resolve(root)), last = resolve(root); folder !== last; last = folder, folder = dirname(folder)) {
    if (manifestIn(folder).workspaces !== undefined) {
      problems.push(`${shownAbove(join(folder, 'package.json'))}, above this checkout, has workspaces, and npm may use that folder's lock file and .npmrc instead`)
    }
    passed.push(folder)
    // Another repository's checkout, or a home folder kept in git, isn't this repository's branch.
    if (isThere(join(folder, '.git')) && isOurs(folder)) {
      for (const above of passed) {
        const manifest = manifestIn(above)
        for (const field of /** @type {const} */ (['packageManager', 'devEngines'])) {
          if (manifest[field] !== undefined && ours[field] === undefined) {
            problems.push(`${shownAbove(join(above, 'package.json'))}, above this checkout, has ${field}, and may choose which node or npm runs`)
          }
        }
        if (git(['-C', above, 'ls-files', '-z', '--', ':(icase)node_modules']) !== '') {
          problems.push(`${shownAbove(join(above, 'node_modules'))}, above this checkout, is committed to its branch, and npm or Node may run what it holds`)
        }
        const up = `${relative(resolve(root), above).replaceAll('\\', '/')}/`
        for (const path of nodeChoosers(up)) {
          const file = resolve(root, path)
          const id = committed().get(relative(folder, file).replaceAll('\\', '/'))
          if (id === undefined || difference(path, id) !== '') {
            problems.push(`${shownAbove(file)}, above this checkout, isn't the default branch's, and may choose which node or npm runs`)
          } else if (namesAFile(path)) {
            problems.push(`${shownAbove(file)}, above this checkout, may name other files, and those aren't compared`)
          }
        }
      }
      passed = []
    }
  }
}

/** Does the default branch's .npmrc name a file or folder of the repository? */
function checkNpmrc() {
  if (kindOf('.npmrc') === 'absent') {
    return
  }
  // As npm reads them: a variable that isn't set stays as it is written, unless it ends in `?`.
  const unquoted = (/** @type {string | undefined} */ x) => x?.replace(/^(["'])(.*)\1$/, '$2')
    .replace(/\$\{([^}?]+)(\??)\}/g, (all, name, optional) => process.env[name] ?? (optional ? '' : all))
  for (const line of readFileSync(join(root, '.npmrc'), 'utf8').split(/\r\n|\r|\n/)) {
    const [, name, raw] = /^\s*([^;#\s[][^=]*?)\s*(?:=\s*(.*?)\s*)?$/.exec(line) ?? []
    const key = unquoted(name?.replace(/\[\]$/, ''))?.replace(/^\/\/.*:/, '').toLowerCase()
    const value = unquoted(raw)?.replace(/^~(?=[\\/])/, homedir())
    if (key === 'node-options' && value && !value.trim().split(/\s+/).every(x => HARMLESS_NODE_OPTION.test(x.replaceAll('_', '-')))) {
      problems.push('.npmrc sets node-options, which can load a file of the repository')
    }
    if (key === undefined || !value || !(NPM_PATHS.includes(key) || (NPM_PROGRAMS.includes(key) && /[\\/]/.test(value)))) {
      continue
    }
    const inside = relative(root, resolve(root, value))
    if (!isAbsolute(inside) && inside !== '..' && !/^\.\.[\\/]/.test(inside)) {
      problems.push(`.npmrc sets ${shown(key)} to a path in the repository, which isn't compared`)
    }
  }
}

function checkLocks() {
  if (JSON.parse(readFileSync(join(root, 'package.json'), 'utf8')).workspaces !== undefined) {
    problems.push("package.json has workspaces, and their own package.json files aren't compared")
  }
  for (const name of LOCKS.filter(x => kindOf(x) !== 'absent')) {
    let packages
    try {
      packages = JSON.parse(readFileSync(join(root, name), 'utf8'))?.packages
    } catch {
      packages = undefined
    }
    if (packages === null || typeof packages !== 'object') {
      problems.push(`${name} isn't a lock file npm 7 or later wrote`)
      continue
    }
    const local = Object.entries(packages).some(([path, x]) => path !== ''
      && (!path.startsWith('node_modules/') || x?.link === true || /^(file:|\.{0,2}[\\/])/i.test(String(x?.resolved ?? ''))))
    if (local) {
      problems.push(`${name} installs from the repository itself, and those files aren't compared`)
    }
  }
}

try {
  if (root === undefined || commit === undefined) {
    throw new Error('usage: node sdd-setup-check.mjs <checkout> <commit>')
  }
  gitFromPathOnly()
  checkFiles()
  checkTree()
  checkAbove()
  // Only a lock that is the default branch's is worth reading.
  if (problems.length === 0) {
    checkNpmrc()
    checkLocks()
  }
} catch (error) {
  console.log(`- the check of this checkout's install files failed: ${shown(String(error instanceof Error ? error.message : error))}`)
  process.exit(COULD_NOT_CHECK)
}
if (problems.length === 0) {
  console.log('same')
}
for (const problem of problems.slice(0, MAX_SHOWN)) {
  console.log(`- ${problem}`)
}
if (problems.length > MAX_SHOWN) {
  console.log(`- and ${problems.length - MAX_SHOWN} more`)
}
process.exit(problems.length === 0 ? 0 : PROBLEMS_FOUND)
