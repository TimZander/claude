// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
// Generates OpenSpec's agent skills and commands from the pinned OpenSpec version, for the
// tools in package.json's "sdd": { "tools": [...] } (default ["claude"]; see sdd-config.mjs).
// Run by hand after `npm ci --ignore-scripts --include=dev` (as setup.sh and /sdd:init
// do), never as an npm lifecycle script: a plain `npm install` must not run OpenSpec. Skipped,
// with a `setup-agent-skills: skipped: <why>` line, in CI (CI, or Azure Pipelines' TF_BUILD,
// set to anything but "", "false" in any case, or "0") and when dev dependencies are absent.
// It runs the OpenSpec the lock file installed, so run it only once you have read the lock.
// The generated files are gitignored and never edited.
//
// OpenSpec keeps its settings (which workflows to generate, as skills, commands or both) in one
// file per user. When that names no profile, `openspec init` saves one there made from the files
// it finds, so with some skills deleted it would drop them for good, in every repository. So
// OpenSpec is given a private settings folder: a copy of the user's settings, with the core
// profile where they name none. The user's file is only read.
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readConfig } from './sdd-config.mjs'

/** @param {string | undefined} value */
const isSet = value => typeof value === 'string' && value !== '' && value.toLowerCase() !== 'false' && value !== '0'
const ciVar = ['CI', 'TF_BUILD'].find(x => isSet(process.env[x]))
if (ciVar !== undefined) {
  console.log(`setup-agent-skills: skipped: ${ciVar} is set (CI)`)
  process.exit(0)
}

/** The user's OpenSpec settings, found as OpenSpec finds them; {} when there are none it could read. */
function userSettings() {
  const base = process.env.XDG_CONFIG_HOME
    || (process.platform === 'win32' ? process.env.APPDATA || join(homedir(), 'AppData', 'Roaming') : join(homedir(), '.config'))
  try {
    const settings = JSON.parse(readFileSync(join(base, 'openspec', 'config.json'), 'utf8'))
    return settings !== null && typeof settings === 'object' && !Array.isArray(settings) ? settings : {}
  } catch {
    return {}
  }
}

const repoRoot = dirname(dirname(dirname(fileURLToPath(import.meta.url))))
const openspecBin = join(repoRoot, 'node_modules', '@fission-ai', 'openspec', 'bin', 'openspec.js')

if (!existsSync(openspecBin)) {
  console.log('setup-agent-skills: skipped: OpenSpec is not installed (dev dependencies omitted?)')
  process.exit(0)
}

let tools
try {
  tools = readConfig(repoRoot).tools.join(',')
} catch (error) {
  console.error(`setup-agent-skills: ${error instanceof Error ? error.message : error}`)
  process.exit(1)
}

let settingsDir
let result
try {
  settingsDir = mkdtempSync(join(tmpdir(), 'sdd-openspec-'))
  mkdirSync(join(settingsDir, 'openspec'))
  writeFileSync(join(settingsDir, 'openspec', 'config.json'), JSON.stringify({ profile: 'core', delivery: 'both', ...userSettings() }))
  result = spawnSync(
    process.execPath,
    [openspecBin, 'init', '--tools', tools, '--no-animation'],
    {
      stdio: 'inherit',
      shell: false,
      cwd: repoRoot,
      env: { ...process.env, OPENSPEC_TELEMETRY: '0', XDG_CONFIG_HOME: settingsDir },
    },
  )
} catch (error) {
  console.error(`setup-agent-skills: cannot give OpenSpec its settings: ${error instanceof Error ? error.message : error}`)
} finally {
  if (settingsDir !== undefined) {
    rmSync(settingsDir, { recursive: true, force: true })
  }
}

if (result === undefined || result.error || result.signal || result.status === null) {
  process.exit(1)
}
process.exit(result.status)
