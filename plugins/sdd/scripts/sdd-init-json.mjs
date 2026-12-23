// JSON edits for sdd-init.sh. Adds what is missing and never overwrites a value the repo
// already set: a different value, or a non-object where sdd adds a key, is reported as a
// warning for the owner to reconcile. The exceptions undo what sdd itself wrote before: an npm
// script still holding the `bash scripts/sdd/...` value of sdd before 0.4.7 is moved to
// `node scripts/sdd/bash.mjs ...`, a `spec:check` sdd wrote before 0.5.5 is moved to
// `node scripts/sdd/check-specs.mjs`, the `engines.node` it wrote before 0.5.13 is moved to the
// current one (all printed as `updated ...`), the `prepare` script it added
// before 0.5.1 is removed, and so is the SessionStart hook it added to .claude/settings.json
// before 0.5.0 (both printed as `removed ...`).
//
//   node sdd-init-json.mjs package  <package.json>  <openspec-version> [<host> [explicit|detected]]
//       Records "sdd": { "host": <host> } for azure-devops, and for any host given explicitly
//       (--host), so a later run without --host keeps it. github found by default isn't written.
//   node sdd-init-json.mjs settings <settings.json> <marketplace-repo>
//   node sdd-init-json.mjs lock     <package.json>
//       Reads only: warns when the lock file beside it (npm-shrinkwrap.json, else
//       package-lock.json) gives OpenSpec a cross-spawn that sdd's override replaces, which
//       `npm ci` refuses as out of sync, or can't be checked.
//   node sdd-init-json.mjs node
//       Checks the Node.js it runs on: exits 1 with the reason when sdd's scripts refuse it, and
//       warns when it is only outside the range sdd supports.
//
// Prints one line per edit (`added ...`, `updated ...`, `removed ...`) or conflict (`warning: ...`).
// Exit status: 0 done, 1 a refused Node.js (node), 2 usage error, 3 the file is not valid JSON.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { basename, dirname, join, resolve } from 'node:path'

const [mode, file, arg, host = 'github', how = 'detected'] = process.argv.slice(2)
// The SessionStart command sdd wrote into .claude/settings.json before 0.5.0 (removed below).
const OLD_SESSION_HOOK = 'bash "$CLAUDE_PROJECT_DIR/scripts/sdd/session-start.sh"'
// The `prepare` script sdd wrote into package.json before 0.5.1 (removed below).
const OLD_PREPARE = 'node scripts/sdd/setup-agent-skills.mjs'
// cross-spawn at least 7.1.1 under OpenSpec: 1.14.1 pins 7.0.6, which has Windows command- and
// argument-injection advisories (GHSA-ghv9-86vm-4v8m, critical; GHSA-m6qr-m48x-3xhh;
// GHSA-w3gc-668g-rf8f) fixed in 7.1.1. An override, not an OpenSpec bump: the scripts read
// OpenSpec's dist/ files, which a major version may move. Scoped to OpenSpec, so the
// repository's own cross-spawn (a direct dependency would make a global override fail with
// EOVERRIDE) and its other dependencies' are left alone.
const OPENSPEC = '@fission-ai/openspec'
const CROSS_SPAWN = '^7.1.1'
const OVERRIDE = `overrides["${OPENSPEC}"]["cross-spawn"]`
// The Node.js versions sdd supports, as package.json engines.node: what OpenSpec's dependencies
// support, without Node 20, which on Windows can run a git.exe from the repository
// (gitFromPathOnly in sdd-archive.mjs) and has had no fixes since April 2026.
const NODE_RANGE = '^22.13.0 || >=23.5.0'
/** Is this Node.js in NODE_RANGE? Kept beside it. @param {string} text x.y.z */
const inNodeRange = text => {
  const [major, minor] = text.split('.').map(Number)
  return (major === 22 && minor >= 13) || (major === 23 && minor >= 5) || major >= 24
}
// The range sdd wrote before 0.5.13 (updated below).
const OLD_NODE_RANGE = '^20.19.0 || ^22.13.0 || >=23.5.0'
if (mode === 'node' && file === undefined) {
  const { gitFromPathOnly } = await import('../template/scripts/sdd/sdd-archive.mjs')
  try {
    gitFromPathOnly()
  } catch (error) {
    console.error(`sdd-init: ${error.message}`)
    process.exit(1)
  }
  if (!inNodeRange(process.versions.node)) {
    console.log(`warning: Node.js ${process.versions.node} is outside the range sdd supports (${NODE_RANGE})`)
  }
  process.exit(0)
}
if (!['package', 'settings', 'lock', 'session-hook'].includes(mode) || !file || (mode !== 'lock' && mode !== 'session-hook' && !arg) || !['github', 'azure-devops'].includes(host) || !['explicit', 'detected'].includes(how)) {
  console.error('usage: sdd-init-json.mjs package <package.json> <openspec-version> [github|azure-devops [explicit|detected]]')
  console.error('       sdd-init-json.mjs settings <settings.json> <marketplace-repo>')
  console.error('       sdd-init-json.mjs lock <package.json>')
  console.error('       sdd-init-json.mjs session-hook <settings.json>   (exit 0: a hook of the repository\'s own runs scripts/sdd/session-start.sh)')
  console.error('       sdd-init-json.mjs node')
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

function isObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

// obj[key] as an object to add to, created when absent; null, with a warning, when the repo set
// it to something else (a string, an array), which is kept.
function field(obj, key, label, adding) {
  if (!(key in obj)) {
    obj[key] = {}
  } else if (!isObject(obj[key])) {
    console.log(`warning: ${label} is ${JSON.stringify(obj[key])}, kept (not an object, so sdd did not add ${adding})`)
    return null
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

if (mode === 'session-hook') {
  process.exit(ownSessionStartHooks(data).length > 0 ? 0 : 1)
}

if (mode === 'package') {
  const deps = field(data, 'devDependencies', 'devDependencies', `devDependencies["${OPENSPEC}"]`)
  if (deps !== null) {
    const pinned = deps['@fission-ai/openspec']
    ensure(deps, '@fission-ai/openspec', arg, 'devDependencies["@fission-ai/openspec"]')
    // 1.14.1 turned "requirement text over 500 characters" from a note into a warning, which
    // `validate --strict` fails, so a repository bumping from 1.14.0 can fail wholesale.
    const have = version(pinned)
    if (pinned !== undefined && pinned !== arg && have !== null && older(have, [1, 14, 1]) && !older(version(arg) ?? [0, 0, 0], [1, 14, 1])) {
      console.log(`warning: before bumping OpenSpec past ${pinned}: from 1.14.1, \`validate --strict\` fails any requirement whose text is over 500 characters (${pinned} only notes it). Split long requirements first (move examples and edge cases into scenarios), then bump in its own PR`)
    }
  }
  const scripts = field(data, 'scripts', 'scripts', "sdd's spec scripts")
  if (scripts !== null) {
    // Through bash.mjs, which finds Git Bash on Windows: npm runs scripts with cmd.exe there,
    // where a bare `bash` is missing or WSL's. A value sdd itself wrote before 0.4.7 is updated;
    // any other value is the repository's own, and kept.
    for (const [key, script, label] of [
      ['openspec', 'scripts/sdd/openspec.sh', 'scripts.openspec'],
      ['spec:validate', 'scripts/sdd/openspec.sh validate --all --strict', 'scripts["spec:validate"]'],
    ]) {
      const value = `node scripts/sdd/bash.mjs ${script}`
      if (scripts[key] === `bash ${script}`) {
        scripts[key] = value
        console.log(`updated ${label} (runs through scripts/sdd/bash.mjs, so it works from cmd.exe on Windows)`)
      }
      ensure(scripts, key, value, label, '; npm runs scripts with cmd.exe on Windows, where a bare `bash` is missing or runs WSL\'s, so a value that calls bash fails there')
    }
    // Node since 0.5.5, with no bash to find or start. Both values sdd wrote before are updated.
    const specCheck = 'node scripts/sdd/check-specs.mjs'
    if (['bash scripts/sdd/check-specs.sh', 'node scripts/sdd/bash.mjs scripts/sdd/check-specs.sh'].includes(scripts['spec:check'])) {
      scripts['spec:check'] = specCheck
      console.log('updated scripts["spec:check"] (runs scripts/sdd/check-specs.mjs directly, without bash)')
    }
    ensure(scripts, 'spec:check', specCheck, 'scripts["spec:check"]', '; npm runs scripts with cmd.exe on Windows, where a bare `bash` is missing or runs WSL\'s, so a value that calls bash fails there')
    ensure(scripts, 'spec:pin', 'node scripts/sdd/sdd-specs.mjs pin', 'scripts["spec:pin"]')
    // Before 0.5.1 sdd added a `prepare` script that ran setup-agent-skills.mjs, and so the
    // OpenSpec CLI, on every plain `npm install`. Only the exact value it wrote is removed; a
    // repository's own value that runs it is kept, with a warning.
    if (scripts.prepare === OLD_PREPARE) {
      delete scripts.prepare
      console.log(`removed scripts.prepare (${OLD_PREPARE}): a plain \`npm install\` ran OpenSpec through it; installing is a person's step, which runs the skill setup itself`)
    }
    for (const key of ['preinstall', 'install', 'postinstall', 'prepare', 'prepublish']) {
      if (typeof scripts[key] === 'string' && scripts[key].includes('setup-agent-skills.mjs')) {
        console.log(`warning: scripts.${key} is ${JSON.stringify(scripts[key])}, kept (it runs setup-agent-skills.mjs, and so OpenSpec, on every plain \`npm install\`; sdd's install step runs the skill setup itself)`)
      }
    }
  }
  const overrides = field(data, 'overrides', 'overrides', OVERRIDE)
  const scoped = overrides === null ? null : field(overrides, OPENSPEC, `overrides["${OPENSPEC}"]`, OVERRIDE)
  if (scoped !== null) {
    ensure(scoped, 'cross-spawn', CROSS_SPAWN, OVERRIDE,
      '; OpenSpec 1.14.1 pins cross-spawn 7.0.6, which has Windows command- and argument-injection advisories fixed in 7.1.1')
  }
  const engines = field(data, 'engines', 'engines', 'engines.node')
  if (engines !== null) {
    if (engines.node === OLD_NODE_RANGE) {
      engines.node = NODE_RANGE
      console.log(`updated engines.node to ${NODE_RANGE} (drops Node 20, which sdd's scripts refuse on Windows)`)
    }
    ensure(engines, 'node', NODE_RANGE, 'engines.node', "; OpenSpec's dependencies also support Node ^20.19.0, but sdd's scripts refuse Node 20 on Windows")
  }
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
} else if (mode === 'lock') {
  checkLock()
  process.exit(0)
} else {
  const env = field(data, 'env', 'env', 'env.OPENSPEC_TELEMETRY')
  if (env !== null) {
    ensure(env, 'OPENSPEC_TELEMETRY', '0', 'env.OPENSPEC_TELEMETRY')
  }
  const markets = field(data, 'extraKnownMarketplaces', 'extraKnownMarketplaces', 'extraKnownMarketplaces["tzander-skills"]')
  if (markets !== null) {
    ensure(markets, 'tzander-skills', { source: { source: 'github', repo: arg } }, 'extraKnownMarketplaces["tzander-skills"]')
  }
  const plugins = field(data, 'enabledPlugins', 'enabledPlugins', 'enabledPlugins["sdd@tzander-skills"]')
  if (plugins !== null) {
    ensure(plugins, 'sdd@tzander-skills', true, 'enabledPlugins["sdd@tzander-skills"]')
  }

  removeOldSessionHook(data)
}

// Before 0.5.0, sdd added a SessionStart hook here that ran the checkout's own
// scripts/sdd/session-start.sh, which installed packages and ran OpenSpec from whatever branch
// was checked out. The plugin's own hook (hooks/hooks.json) reports instead, so that entry is
// removed: only the exact command sdd wrote, and the groups and keys it leaves empty. Any other
// SessionStart command that mentions scripts/sdd/session-start.sh is the repository's own
// (a wrapper, a compound command): kept, with a warning, since it still runs checkout code.
/**
 * The repository's own SessionStart commands that run scripts/sdd/session-start.sh: every one
 * that mentions it but the exact command sdd wrote before 0.5.0.
 * @param {any} settings
 * @returns {string[]}
 */
function ownSessionStartHooks(settings) {
  const hooks = settings?.hooks
  if (hooks === null || typeof hooks !== 'object' || Array.isArray(hooks) || !Array.isArray(hooks.SessionStart)) {
    return []
  }
  const commands = []
  for (const group of hooks.SessionStart) {
    for (const hook of Array.isArray(group?.hooks) ? group.hooks : []) {
      if (hook !== null && typeof hook === 'object' && typeof hook.command === 'string'
        && hook.command.trim() !== OLD_SESSION_HOOK && /scripts[\\/]sdd[\\/]session-start\.sh/.test(hook.command)) {
        commands.push(hook.command)
      }
    }
  }
  return commands
}

function removeOldSessionHook(settings) {
  const hooks = settings.hooks
  if (hooks === null || typeof hooks !== 'object' || Array.isArray(hooks) || !Array.isArray(hooks.SessionStart)) {
    return
  }
  const isHook = hook => hook !== null && typeof hook === 'object' && typeof hook.command === 'string'
  const isOld = hook => isHook(hook) && hook.command.trim() === OLD_SESSION_HOOK
  for (const command of ownSessionStartHooks(settings)) {
    console.log(`warning: hooks.SessionStart command ${JSON.stringify(command)} runs the checkout's scripts/sdd/session-start.sh, kept (sdd's own hook only reports now; a hook that runs checkout code at session start runs an unreviewed branch's code)`)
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

// Whether a lock-file version is one the override accepts: a plain 7.x.y of at least 7.1.1.
function overrideAccepts(text) {
  const m = /^7\.(\d+)\.(\d+)$/.exec(String(text))
  return m !== null && (Number(m[1]) > 1 || (Number(m[1]) === 1 && Number(m[2]) >= 1))
}

// Warns when the lock gives OpenSpec, or anything under it, a cross-spawn the override replaces:
// `npm ci` then refuses the lock as out of sync with package.json. Silent when the repository
// set its own value for the override (package mode warned about that) or has no lock (sdd-init
// warns about that itself).
function checkLock() {
  const value = isObject(data.overrides) && isObject(data.overrides[OPENSPEC]) ? data.overrides[OPENSPEC]['cross-spawn'] : undefined
  if (value !== CROSS_SPAWN) {
    return
  }
  const dir = dirname(file)
  const name = ['npm-shrinkwrap.json', 'package-lock.json'].find(x => existsSync(join(dir, x)))
  if (name === undefined) {
    return
  }
  const fix = 'regenerate it with npm 8.3 or later (older npm ignores overrides) by running `npm install --package-lock-only --ignore-scripts`, which installs nothing and runs no scripts, and commit it'
  let lock
  try {
    lock = JSON.parse(readFileSync(join(dir, name), 'utf8'))
  } catch (error) {
    console.log(`warning: cannot read ${name} (${error.message}), so its cross-spawn was not checked against ${OVERRIDE} (${CROSS_SPAWN})`)
    return
  }
  if (isObject(lock) && typeof lock.lockfileVersion === 'number' && lock.lockfileVersion < 2) {
    console.log(`warning: ${name} is lockfileVersion ${lock.lockfileVersion}, which has no "packages" to check its cross-spawn against ${OVERRIDE} (${CROSS_SPAWN}): ${fix}`)
    return
  }
  const packages = isObject(lock) && isObject(lock.packages) ? lock.packages : {}
  // Node's lookup: <from>/node_modules/<dep>, then each enclosing node_modules up to the root.
  const find = (from, dep) => {
    let base = from
    for (;;) {
      const path = base === '' ? `node_modules/${dep}` : `${base}/node_modules/${dep}`
      if (isObject(packages[path])) {
        // A linked package (a workspace, a file: dependency) lives at its "resolved" path.
        const target = packages[path].link === true ? packages[path].resolved : undefined
        return typeof target === 'string' && isObject(packages[target]) ? target : path
      }
      if (base === '') {
        return null
      }
      const i = base.lastIndexOf('/node_modules/')
      base = i < 0 ? '' : base.slice(0, i)
    }
  }
  const start = find('', OPENSPEC)
  // Only a lock with its "packages" map is npm's; anything else (a placeholder `{}`) is left alone.
  if (start === null && isObject(lock.packages)) {
    console.log(`warning: ${name} has no ${OPENSPEC}, which package.json now lists, so \`npm ci\` refuses the lock as out of sync with package.json: ${fix}`)
    return
  }
  const seen = new Set(start === null ? [] : [start])
  const queue = [...seen]
  const stale = []
  while (queue.length > 0) {
    const path = queue.shift()
    const entry = packages[path]
    if (path.endsWith('node_modules/cross-spawn') && !overrideAccepts(entry.version)) {
      stale.push(`${entry.version ?? '(no version)'} at ${path}`)
    }
    for (const dep of Object.keys({ ...entry.dependencies, ...entry.optionalDependencies })) {
      const found = find(path, dep)
      if (found !== null && !seen.has(found)) {
        seen.add(found)
        queue.push(found)
      }
    }
  }
  if (stale.length > 0) {
    console.log(`warning: ${name} gives OpenSpec cross-spawn ${stale.join(', ')}, which ${OVERRIDE} (${CROSS_SPAWN}) replaces, so \`npm ci\` refuses the lock: ${fix}`)
  }
}

const out = JSON.stringify(data, null, 2) + '\n'
if (out !== raw) {
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, out)
}
