// JSON edits for sdd-init.sh. Adds what is missing and never overwrites a value the repo
// already set: a different value is reported as a warning for the owner to reconcile. The one
// exception: an npm script still holding the `bash scripts/sdd/...` value sdd itself wrote
// before 0.4.7 is moved to `node scripts/sdd/bash.mjs ...` (printed as `updated ...`).
//
//   node sdd-init-json.mjs package  <package.json>  <openspec-version> [<host> [explicit|detected]]
//       Records "sdd": { "host": <host> } for azure-devops, and for any host given explicitly
//       (--host), so a later run without --host keeps it. github found by default isn't written.
//   node sdd-init-json.mjs settings <settings.json> <marketplace-repo>
//
// Prints one line per edit (`added ...`, `updated ...`) or conflict (`warning: ...`).
// Exit status: 0 done, 2 usage error, 3 the file is not valid JSON.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { basename, dirname, resolve } from 'node:path'

const [mode, file, arg, host = 'github', how = 'detected'] = process.argv.slice(2)
if (!['package', 'settings'].includes(mode) || !file || !arg || !['github', 'azure-devops'].includes(host) || !['explicit', 'detected'].includes(how)) {
  console.error('usage: sdd-init-json.mjs package <package.json> <openspec-version> [github|azure-devops [explicit|detected]]')
  console.error('       sdd-init-json.mjs settings <settings.json> <marketplace-repo>')
  process.exit(2)
}

let data = {}
let raw = ''
if (existsSync(file)) {
  raw = readFileSync(file, 'utf8')
  try {
    data = JSON.parse(raw)
  } catch (error) {
    console.error(`sdd-init: ${file} is not valid JSON: ${error.message}`)
    process.exit(3)
  }
} else if (mode === 'package') {
  data = { name: basename(resolve(dirname(file))).toLowerCase().replace(/[^a-z0-9._-]/g, '-'), private: true }
  console.log(`added ${file}`)
}

// Sets obj[key] = value when absent; reports a conflict when present and different.
function ensure(obj, key, value, label, why = '') {
  if (!(key in obj)) {
    obj[key] = value
    console.log(`added ${label}`)
  } else if (JSON.stringify(obj[key]) !== JSON.stringify(value)) {
    console.log(`warning: ${label} is ${JSON.stringify(obj[key])}, kept (sdd expects ${JSON.stringify(value)}${why})`)
  }
}

function section(obj, key) {
  if (typeof obj[key] !== 'object' || obj[key] === null || Array.isArray(obj[key])) {
    obj[key] = {}
  }
  return obj[key]
}

// x.y.z as numbers, or null for anything else (a range, a tag).
function version(text) {
  const m = /^(\d+)\.(\d+)\.(\d+)$/.exec(String(text))
  return m === null ? null : m.slice(1).map(Number)
}

function older(a, b) {
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) {
      return a[i] < b[i]
    }
  }
  return false
}

if (mode === 'package') {
  const deps = section(data, 'devDependencies')
  const pinned = deps['@fission-ai/openspec']
  ensure(deps, '@fission-ai/openspec', arg, 'devDependencies["@fission-ai/openspec"]')
  // 1.14.1 turned "requirement text over 500 characters" from a note into a warning, which
  // `validate --strict` fails, so a repository bumping from 1.14.0 can fail wholesale.
  const have = version(pinned)
  if (pinned !== undefined && pinned !== arg && have !== null && older(have, [1, 14, 1]) && !older(version(arg) ?? [0, 0, 0], [1, 14, 1])) {
    console.log(`warning: before bumping OpenSpec past ${pinned}: from 1.14.1, \`validate --strict\` fails any requirement whose text is over 500 characters (${pinned} only notes it). Split long requirements first (move examples and edge cases into scenarios), then bump in its own PR`)
  }
  const scripts = section(data, 'scripts')
  // Through bash.mjs, which finds Git Bash on Windows: npm runs scripts with cmd.exe there,
  // where a bare `bash` is missing or WSL's. A value sdd itself wrote before 0.4.7 is updated;
  // any other value is the repository's own, and kept.
  for (const [key, script, label] of [
    ['openspec', 'scripts/sdd/openspec.sh', 'scripts.openspec'],
    ['spec:validate', 'scripts/sdd/openspec.sh validate --all --strict', 'scripts["spec:validate"]'],
    ['spec:check', 'scripts/sdd/check-specs.sh', 'scripts["spec:check"]'],
  ]) {
    const value = `node scripts/sdd/bash.mjs ${script}`
    if (scripts[key] === `bash ${script}`) {
      scripts[key] = value
      console.log(`updated ${label} (runs through scripts/sdd/bash.mjs, so it works from cmd.exe on Windows)`)
    }
    ensure(scripts, key, value, label, '; npm runs scripts with cmd.exe on Windows, where a bare `bash` is missing or runs WSL\'s, so a value that calls bash fails there')
  }
  ensure(scripts, 'spec:pin', 'node scripts/sdd/sdd-specs.mjs pin', 'scripts["spec:pin"]')
  ensure(scripts, 'prepare', 'node scripts/sdd/setup-agent-skills.mjs', 'scripts.prepare')
  // Azure DevOps is written, so every later run and /sdd:archive-pr read the same host; so is a
  // host given with --host, so a later run doesn't detect it away. GitHub found by default is
  // the default, and isn't written. A non-object "sdd" is left for sdd-config to report.
  if (host === 'azure-devops' || how === 'explicit') {
    if (data.sdd === undefined || (typeof data.sdd === 'object' && data.sdd !== null && !Array.isArray(data.sdd))) {
      ensure(section(data, 'sdd'), 'host', host, 'sdd.host')
    } else {
      console.log('warning: package.json "sdd" is not an object, so sdd.host was not recorded')
    }
  }
} else {
  ensure(section(data, 'env'), 'OPENSPEC_TELEMETRY', '0', 'env.OPENSPEC_TELEMETRY')
  ensure(section(data, 'extraKnownMarketplaces'), 'tzander-skills',
    { source: { source: 'github', repo: arg } }, 'extraKnownMarketplaces["tzander-skills"]')
  ensure(section(data, 'enabledPlugins'), 'sdd@tzander-skills', true, 'enabledPlugins["sdd@tzander-skills"]')

  // The SessionStart hook: added once, next to any hooks the repo already has.
  const hooks = section(data, 'hooks')
  if (!Array.isArray(hooks.SessionStart)) {
    hooks.SessionStart = []
  }
  const present = JSON.stringify(hooks.SessionStart).includes('scripts/sdd/session-start.sh')
  if (!present) {
    hooks.SessionStart.push({
      hooks: [{ type: 'command', command: 'bash "$CLAUDE_PROJECT_DIR/scripts/sdd/session-start.sh"' }],
    })
    console.log('added hooks.SessionStart (scripts/sdd/session-start.sh)')
  }
}

const out = JSON.stringify(data, null, 2) + '\n'
if (out !== raw) {
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, out)
}
