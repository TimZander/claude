// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
// Generates OpenSpec's agent skills and commands from the pinned OpenSpec version, for the
// tools in package.json's "sdd": { "tools": [...] } (default ["claude"]; see sdd-config.mjs).
// Run by hand after `npm ci --ignore-scripts --include=dev` (as session-start.sh and /sdd:init
// do), never as an npm lifecycle script: a plain `npm install` must not run OpenSpec. Skipped,
// with a `setup-agent-skills: skipped: <why>` line, in CI (CI, or Azure Pipelines' TF_BUILD,
// set to anything but "", "false" in any case, or "0") and when dev dependencies are absent.
// It runs the OpenSpec the lock file installed, so run it only once you have read the lock.
// The generated files are gitignored and never edited.
import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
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

const result = spawnSync(
  process.execPath,
  [openspecBin, 'init', '--tools', tools, '--no-animation'],
  {
    stdio: 'inherit',
    shell: false,
    cwd: repoRoot,
    env: { ...process.env, OPENSPEC_TELEMETRY: '0' },
  },
)

if (result.error || result.signal || result.status === null) {
  process.exit(1)
}
process.exit(result.status)
