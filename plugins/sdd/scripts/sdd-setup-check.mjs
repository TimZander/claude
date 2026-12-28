// Part of the sdd plugin's sdd-setup.sh. Runs from the installed plugin, and runs nothing from
// the checkout it checks.
//
//   node sdd-setup-check.mjs <checkout> <commit>
//
// Would setting up <checkout> run only what <commit>, the default branch, holds? It compares what
// decides that, as it is on disk (git can be told to ignore a change, and npm and Node read the disk):
//   - package.json, package-lock.json, npm-shrinkwrap.json and .npmrc: the same, or absent from both;
//   - scripts/sdd/: the same files, and no others, ignored ones included.
// A file is the same when its bytes are <commit>'s, or are once Windows line endings are undone;
// a shell script's must be exactly <commit>'s, since bash can read a carriage return as text.
// It also refuses what could bring other code in, or send what setup writes elsewhere:
//   - node_modules in the branch, or a link in its place (`npm ci` would empty the link's target);
//   - a symlink or submodule in the branch that isn't the same in <commit>;
//   - a lock file, though it is <commit>'s, that installs a folder or a file of the repository:
//     those aren't compared, and nor are the package.json files that `workspaces` names.
// It can't see what an earlier checkout of a branch wrote into node_modules: sdd-setup.sh always
// installs afresh.
//
// Prints a `- ` line for each problem. Exits 0 with none, 1 with some, 3 if it couldn't check.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { lstatSync, readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { cleanEnv, gitFromPathOnly } from '../template/scripts/sdd/sdd-archive.mjs'
import { isSpecialMode, listTop, tracksNodeModules, treeEntries } from '../template/scripts/sdd/sdd-config.mjs'

const LOCKS = ['package-lock.json', 'npm-shrinkwrap.json']
const FILES = ['package.json', ...LOCKS, '.npmrc']
const SCRIPTS = 'scripts/sdd'
const SETUP = `${SCRIPTS}/setup.sh`
const MAX_FILE_BYTES = 16 * 1024 * 1024
const MAX_GIT_BYTES = 256 * 1024 * 1024
const MAX_SHOWN = 10
const SHA256_LENGTH = 64

const [root, commit] = process.argv.slice(2)
/** @type {string[]} */
const problems = []

/** A name from the checkout, safe in a line of output. @param {string} name */
const shown = name => name.replace(/[^\x20-\x7e]/g, '?').replaceAll('`', '?')

/** @param {string[]} args */
function git(args) {
  const { status, stdout, stderr, error } = spawnSync('git', ['-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', ...args], {
    cwd: root, env: cleanEnv(), encoding: 'utf8', maxBuffer: MAX_GIT_BYTES,
  })
  if (error || status !== 0) {
    throw new Error(`git ${args[0]} failed: ${error?.message ?? stderr.trim()}`)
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
    if (error?.code === 'ENOENT') {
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
  return rel.endsWith('.sh') && blobId(bytes, id) !== id
    ? 'has Windows line endings here, and is otherwise the default branch\'s: the repository needs `*.sh text eol=lf` in .gitattributes'
    : ''
}

/** Every path under a folder that isn't itself a folder. @param {string} rel @returns {string[]} */
function pathsUnder(rel) {
  return readdirSync(join(root, rel), { withFileTypes: true })
    .flatMap(x => (x.isDirectory() ? pathsUnder(`${rel}/${x.name}`) : [`${rel}/${x.name}`]))
}

/** The ids of the files <commit> holds at these paths. @param {string[]} paths */
function committed(paths) {
  const lines = git(['ls-tree', '-r', '-z', '--full-tree', '--end-of-options', commit, ...paths]).split('\0').filter(x => x !== '')
  return new Map(lines.map(x => [x.slice(x.indexOf('\t') + 1), x.split(/[ \t]/)[2]]))
}

function checkFiles() {
  const wanted = committed([...FILES, SCRIPTS])
  if (!wanted.has(SETUP)) {
    problems.push(`the default branch has no ${SETUP}`)
    return
  }
  const onDisk = FILES.filter(x => kindOf(x) !== 'absent')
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
  // Only a lock that is the default branch's is worth reading.
  if (problems.length === 0) {
    checkLocks()
  }
} catch (error) {
  console.error(`sdd-setup-check: ${error instanceof Error ? error.message : error}`)
  process.exit(3)
}
for (const problem of problems.slice(0, MAX_SHOWN)) {
  console.log(`- ${problem}`)
}
if (problems.length > MAX_SHOWN) {
  console.log(`- and ${problems.length - MAX_SHOWN} more`)
}
process.exit(problems.length === 0 ? 0 : 1)
