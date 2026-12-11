// Part of the sdd plugin's SessionStart hook (session-report.sh). Runs from the installed
// plugin, never from the checkout it reports on.
//
//   node install-state.mjs <repo-dir>
//
// Was <repo-dir>/node_modules installed from its lock file? Reads three files as JSON data and
// runs nothing from the checkout: the lock (npm-shrinkwrap.json if present, as `npm ci` prefers
// it, else package-lock.json), npm's record of the last install (node_modules/.package-lock.json)
// and OpenSpec's package.json. The comparison is the plugin's own copy of installProblems (the
// rule sdd-azure.mjs `installed` applies), imported from the plugin's template, not from the
// repository's scripts/sdd/.
//
// Prints one line: `ok`, `nolock`, `missing` (no install record), `mismatch <n>` (n problems),
// or `unreadable` (a file that isn't JSON, or a lock npm 6 wrote). Always exits 0.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { installProblems } from '../template/scripts/sdd/sdd-azure.mjs'

const root = process.argv[2] ?? '.'
const say = line => {
  process.stdout.write(`${line}\n`)
  process.exit(0)
}

const shrinkwrap = join(root, 'npm-shrinkwrap.json')
const lockFile = existsSync(shrinkwrap) ? shrinkwrap : join(root, 'package-lock.json')
const record = join(root, 'node_modules', '.package-lock.json')
if (!existsSync(lockFile)) {
  say('nolock')
}
if (!existsSync(record)) {
  say('missing')
}

const read = file => JSON.parse(readFileSync(file, 'utf8'))
try {
  const lock = read(lockFile)
  const installed = read(record)
  const openspecJson = join(root, 'node_modules', '@fission-ai', 'openspec', 'package.json')
  const openspecVersion = existsSync(openspecJson) ? read(openspecJson)?.version : undefined
  const problems = installProblems({ lock, installed, openspecVersion })
  say(problems.length === 0 ? 'ok' : `mismatch ${problems.length}`)
} catch {
  say('unreadable')
}
