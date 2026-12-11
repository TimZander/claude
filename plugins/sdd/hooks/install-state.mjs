// Part of the sdd plugin's SessionStart hook (session-report.sh). Runs from the installed plugin,
// never from the checkout it reports on.
//
//   node install-state.mjs <repo-dir>
//
// Was <repo-dir>/node_modules installed from its lock file? Reads three files as JSON data and
// runs nothing from the checkout: the lock (npm-shrinkwrap.json if present, as `npm ci` prefers
// it, else package-lock.json), npm's record of the last install (node_modules/.package-lock.json)
// and OpenSpec's package.json. The comparison is the plugin's own copy of installProblems (the
// rule sdd-azure.mjs `installed` applies), imported from the plugin's template, not from the
// repository's scripts/sdd/. Each file is opened without following a symlink or waiting on a
// pipe, and read only if what was opened is a regular file of at most 16 MiB (a real lock is a
// few MiB): a branch can't make it parse without bound. session-report.sh also stops it after
// 8 seconds.
//
// Prints one line: `ok`, `nolock`, `missing <lock>` (no install record), `mismatch <lock>`,
// `unreadable <file>` (a file that couldn't be read, isn't JSON, or is a lock npm 6 wrote), or
// `unsafe <file>` (not a regular file of at most 16 MiB). <lock> and <file> are fixed names,
// relative to <repo-dir>. Exits 0 with one of these, non-zero only if this script itself fails.
import { closeSync, constants, fstatSync, lstatSync, openSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { InputError, installProblems } from '../template/scripts/sdd/sdd-azure.mjs'

const MAX_BYTES = 16 * 1024 * 1024
// O_NOFOLLOW and O_NONBLOCK don't exist on Windows, where the lstat check below stands alone.
const OPEN_FLAGS = constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0) | (constants.O_NONBLOCK ?? 0)
const root = process.argv[2]

/** Not a regular file of at most MAX_BYTES. */
class Unsafe extends Error {}
/** Couldn't be read, or isn't JSON. */
class Unreadable extends Error {}

/** @param {string} rel @returns {'absent' | 'file' | 'unsafe'} */
function state(rel) {
  let stat
  try {
    stat = lstatSync(join(root, rel))
  } catch {
    return 'absent'
  }
  return stat.isFile() && stat.size <= MAX_BYTES ? 'file' : 'unsafe'
}

/** The parsed JSON of a file `state` called a regular file, checked again on what was opened. */
function readJson(rel) {
  let fd
  try {
    fd = openSync(join(root, rel), OPEN_FLAGS)
  } catch (error) {
    throw error?.code === 'ELOOP' ? new Unsafe(rel) : new Unreadable(rel)
  }
  try {
    const stat = fstatSync(fd)
    if (!stat.isFile() || stat.size > MAX_BYTES) {
      throw new Unsafe(rel)
    }
    return JSON.parse(readFileSync(fd, 'utf8'))
  } catch (error) {
    throw error instanceof Unsafe ? error : new Unreadable(rel)
  } finally {
    closeSync(fd)
  }
}

/** @param {string} rel */
const shown = rel => rel.split('\\').join('/')

function result() {
  if (root === undefined) {
    throw new Error('usage: node install-state.mjs <repo-dir>')
  }
  const lockName = state('npm-shrinkwrap.json') === 'absent' ? 'package-lock.json' : 'npm-shrinkwrap.json'
  const recordName = join('node_modules', '.package-lock.json')
  const openspecName = join('node_modules', '@fission-ai', 'openspec', 'package.json')
  const files = { lock: state(lockName), record: state(recordName), openspec: state(openspecName) }
  if (files.lock === 'absent') {
    return 'nolock'
  }
  for (const [key, name] of [['lock', lockName], ['record', recordName], ['openspec', openspecName]]) {
    if (files[key] === 'unsafe') {
      return `unsafe ${shown(name)}`
    }
  }
  if (files.record === 'absent') {
    return `missing ${lockName}`
  }
  try {
    const lock = readJson(lockName)
    const installed = readJson(recordName)
    const openspecVersion = files.openspec === 'file' ? readJson(openspecName)?.version : undefined
    return installProblems({ lock, installed, openspecVersion }).length === 0 ? 'ok' : `mismatch ${lockName}`
  } catch (error) {
    if (error instanceof Unsafe) {
      return `unsafe ${shown(error.message)}`
    }
    if (error instanceof Unreadable) {
      return `unreadable ${shown(error.message)}`
    }
    // installProblems throws InputError for a lock or record without `packages` (npm 6). A bug
    // in this script isn't caught: it fails loudly, and the hook says the check failed.
    if (error instanceof InputError) {
      return `unreadable ${lockName}`
    }
    throw error
  }
}

process.stdout.write(`${result()}\n`)
