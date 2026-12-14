// JSON edits for sdd-init.sh. Adds what is missing and never overwrites a value the repo
// already set: a different value is reported as a warning for the owner to reconcile. The
// exceptions undo what sdd itself wrote before: an npm script still holding the
// `bash scripts/sdd/...` value of sdd before 0.4.7 is moved to `node scripts/sdd/bash.mjs ...`
// (printed as `updated ...`), and the SessionStart hook sdd added to .claude/settings.json
// before 0.5.0 is removed (printed as `removed ...`).
//
//   node sdd-init-json.mjs package  <package.json>  <openspec-version> [<host> [explicit|detected]]
//       Records "sdd": { "host": <host> } for azure-devops, and for any host given explicitly
//       (--host), so a later run without --host keeps it. github found by default isn't written.
//   node sdd-init-json.mjs settings <settings.json> <marketplace-repo>
//
// Prints one line per edit (`added ...`, `updated ...`, `removed ...`) or conflict (`warning: ...`).
// Exit status: 0 done, 2 usage error, 3 the file is not valid JSON.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { basename, dirname, resolve } from 'node:path'

const [mode, file, arg, host = 'github', how = 'detected'] = process.argv.slice(2)
// The SessionStart command sdd wrote into .claude/settings.json before 0.5.0 (removed below).
const OLD_SESSION_HOOK = 'bash "$CLAUDE_PROJECT_DIR/scripts/sdd/session-start.sh"'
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
// The `prepare` script sdd wrote into package.json before 0.5.1 (removed below).
const OLD_PREPARE = 'node scripts/sdd/setup-agent-skills.mjs'
// cross-spawn at least 7.1.1: OpenSpec 1.14.1 pins 7.0.6, which has Windows command- and
// argument-injection advisories (GHSA-ghv9-86vm-4v8m, critical; GHSA-m6qr-m48x-3xhh;
// GHSA-w3gc-668g-rf8f) fixed in 7.1.1. An override, not an OpenSpec bump: the scripts read
// OpenSpec's dist/ files, which a major version may move.
const CROSS_SPAWN = '^7.1.1'
// The Node.js versions OpenSpec's dependencies support, as package.json engines.node.
const NODE_RANGE = '^20.19.0 || ^22.13.0 || >=23.5.0'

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
  // Before 0.5.1 sdd added a `prepare` script that ran setup-agent-skills.mjs, and so the
  // OpenSpec CLI, on every plain `npm install`. Only the exact value it wrote is removed; a
  // repository's own value that runs it is kept, with a warning.
  if (scripts.prepare === OLD_PREPARE) {
    delete scripts.prepare
    console.log(`removed scripts.prepare (${OLD_PREPARE}): a plain \`npm install\` ran OpenSpec through it; installing is a person's step, which runs the skill setup itself`)
  } else if (typeof scripts.prepare === 'string' && scripts.prepare.includes('setup-agent-skills')) {
    console.log(`warning: scripts.prepare is ${JSON.stringify(scripts.prepare)}, kept (it runs setup-agent-skills.mjs, and so OpenSpec, on every plain \`npm install\`; sdd's install step runs the skill setup itself)`)
  }
  ensure(section(data, 'overrides'), 'cross-spawn', CROSS_SPAWN, 'overrides["cross-spawn"]',
    "; OpenSpec 1.14.1 pins cross-spawn 7.0.6, which has Windows command-injection advisories fixed in 7.1.1")
  // The pinned OpenSpec CLI's @inquirer/* dependencies need one of these.
  ensure(section(data, 'engines'), 'node', NODE_RANGE, 'engines.node', "; the pinned OpenSpec CLI's @inquirer/* dependencies need it")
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

  removeOldSessionHook(data)
}

// Before 0.5.0, sdd added a SessionStart hook here that ran the checkout's own
// scripts/sdd/session-start.sh, which installed packages and ran OpenSpec from whatever branch
// was checked out. The plugin's own hook (hooks/hooks.json) reports instead, so that entry is
// removed: only the exact command sdd wrote, and the groups and keys it leaves empty. Any other
// SessionStart command that mentions scripts/sdd/session-start.sh is the repository's own
// (a wrapper, a compound command): kept, with a warning, since it still runs checkout code.
function removeOldSessionHook(settings) {
  const hooks = settings.hooks
  if (hooks === null || typeof hooks !== 'object' || Array.isArray(hooks) || !Array.isArray(hooks.SessionStart)) {
    return
  }
  const isHook = hook => hook !== null && typeof hook === 'object' && typeof hook.command === 'string'
  const isOld = hook => isHook(hook) && hook.command.trim() === OLD_SESSION_HOOK
  for (const group of hooks.SessionStart) {
    for (const hook of Array.isArray(group?.hooks) ? group.hooks : []) {
      if (isHook(hook) && !isOld(hook) && /scripts[\\/]sdd[\\/]session-start\.sh/.test(hook.command)) {
        console.log(`warning: hooks.SessionStart command ${JSON.stringify(hook.command)} runs the checkout's scripts/sdd/session-start.sh, kept (sdd's own hook only reports now; a hook that runs checkout code at session start runs an unreviewed branch's code)`)
      }
    }
  }
  let removed = 0
  const groups = []
  for (const group of hooks.SessionStart) {
    if (group === null || typeof group !== 'object' || !Array.isArray(group.hooks)) {
      groups.push(group)
      continue
    }
    const kept = group.hooks.filter(x => !isOld(x))
    removed += group.hooks.length - kept.length
    if (kept.length > 0) {
      groups.push(kept.length === group.hooks.length ? group : { ...group, hooks: kept })
    }
  }
  if (removed === 0) {
    return
  }
  if (groups.length > 0) {
    hooks.SessionStart = groups
  } else {
    delete hooks.SessionStart
  }
  if (Object.keys(hooks).length === 0) {
    delete settings.hooks
  }
  console.log('removed hooks.SessionStart (scripts/sdd/session-start.sh): the sdd plugin\'s own hook reports the repository\'s state now, and runs nothing from the checkout')
}

const out = JSON.stringify(data, null, 2) + '\n'
if (out !== raw) {
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, out)
}
