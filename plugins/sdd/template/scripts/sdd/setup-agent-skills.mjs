// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
// Generates OpenSpec's agent skills and commands from the pinned OpenSpec version, for the
// tools in package.json's "sdd": { "tools": [...] } (default ["claude"]; see sdd-config.mjs).
// Runs as the `prepare` script on a plain `npm install`, and by hand after
// `npm ci --ignore-scripts --include=dev`, which skips `prepare` (as session-start.sh and
// /sdd:init do); skipped in CI (CI, or Azure Pipelines' TF_BUILD, set to anything but
// "", "false" or "0") and when dev dependencies are absent.
// It runs the OpenSpec the lock file installed, so run it only once you have read the lock.
// The generated files are gitignored and never edited.
import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readConfig } from './sdd-config.mjs'

/** @param {string | undefined} value */
const set = value => typeof value === 'string' && value !== '' && value.toLowerCase() !== 'false' && value !== '0'
if (set(process.env.CI) || set(process.env.TF_BUILD)) {
  process.exit(0)
}

const repoRoot = dirname(dirname(dirname(fileURLToPath(import.meta.url))))
const openspecBin = join(repoRoot, 'node_modules', '@fission-ai', 'openspec', 'bin', 'openspec.js')

if (!existsSync(openspecBin)) {
  console.log('OpenSpec is not installed (dev dependencies omitted?); skipped generating agent skills.')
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
