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
// repository's scripts/sdd/. Each file is read only if it is a regular file, not a symlink, of at
// most 64 MiB: a branch can't stall or exhaust memory at session start through it.
//
// Prints one line: `ok`, `nolock`, `missing <lock>` (no install record), `mismatch <lock>`,
// `unreadable <lock>` (a file that isn't JSON, or a lock npm 6 wrote), or `unsafe <file>` (one
// of the files isn't a regular file of at most 64 MiB). <lock> and <file> are fixed names,
// relative to <repo-dir>. Exits 0 with one of these, non-zero only if this script itself fails.
import { existsSync, lstatSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { InputError, installProblems } from '../template/scripts/sdd/sdd-azure.mjs'

const MAX_BYTES = 64 * 1024 * 1024
const root = process.argv[2]

/** @param {string} rel */
function state(rel) {
  const file = join(root, rel)
  let stat
  try {
    stat = lstatSync(file)
  } catch {
    return 'absent'
  }
  return stat.isFile() && stat.size <= MAX_BYTES ? 'file' : 'unsafe'
}

function result() {
  if (root === undefined) {
    throw new Error('usage: node install-state.mjs <repo-dir>')
  }
  const lockName = existsSync(join(root, 'npm-shrinkwrap.json')) || state('npm-shrinkwrap.json') === 'unsafe'
    ? 'npm-shrinkwrap.json'
    : 'package-lock.json'
  const recordName = join('node_modules', '.package-lock.json')
  const openspecName = join('node_modules', '@fission-ai', 'openspec', 'package.json')
  const files = { lock: state(lockName), record: state(recordName), openspec: state(openspecName) }
  if (files.lock === 'absent') {
    return 'nolock'
  }
  for (const [key, name] of [['lock', lockName], ['record', recordName], ['openspec', openspecName]]) {
    if (files[key] === 'unsafe') {
      return `unsafe ${name.split('\\').join('/')}`
    }
  }
  if (files.record === 'absent') {
    return `missing ${lockName}`
  }
  const read = rel => JSON.parse(readFileSync(join(root, rel), 'utf8'))
  try {
    const lock = read(lockName)
    const installed = read(recordName)
    const openspecVersion = files.openspec === 'file' ? read(openspecName)?.version : undefined
    return installProblems({ lock, installed, openspecVersion }).length === 0 ? 'ok' : `mismatch ${lockName}`
  } catch (error) {
    // installProblems throws InputError for a lock without `packages` (npm 6); anything else
    // reaching here is a JSON.parse error. A bug in this script isn't caught: it fails loudly.
    if (error instanceof SyntaxError || error instanceof InputError) {
      return `unreadable ${lockName}`
    }
    throw error
  }
}

process.stdout.write(`${result()}\n`)
