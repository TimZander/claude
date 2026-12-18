// PROTOTYPE, not installed by sdd-init yet.
//
// Is <result> a faithful archive of <base>? Unlike `sdd-archive.sh verify`, this does not run
// `openspec archive` again and compare bytes. It checks the result against the deltas,
// requirement by requirement, so the check still holds if whatever writes the archive (the
// OpenSpec merge engine, or an agent reconciling the specs) does not produce identical bytes.
//
//   node sdd-conform.mjs [-C <repo>] --base <rev> --result <rev> [--cli-root <dir>]
//
// <result> conforms when all of these hold:
//   - Nothing outside openspec/ changed, and nothing in it is a symbolic link or submodule.
//   - Every folder it adds under openspec/changes/archive/ is a dated folder of a change active
//     on <base>, each change at most once. Its contents are identical to that change's folder
//     on <base> (same git tree), and the change's folder is gone from openspec/changes/.
//   - Nothing else under openspec/changes/ changed: no other active change, no archived history.
//   - A main spec that none of the archived changes' deltas touch is unchanged.
//   - In a main spec the deltas do touch, applying the deltas to the base's requirements, change
//     by change in archive order (ascending byte order), gives exactly the result's
//     requirements: the same names, and each block's text equal after normalisation (line
//     endings, trailing whitespace, runs of blank lines). Their order may differ. Within one
//     delta the operations apply as OpenSpec applies them: RENAMED, REMOVED, MODIFIED, ADDED.
//   - Everything in such a spec outside its requirement blocks (title, Purpose, other sections)
//     is unchanged, after the same normalisation. A spec the deltas create may have any
//     preamble; a spec whose last requirement a delta removes may be deleted.
//   - A delta that OpenSpec would refuse to apply makes it fail too: MODIFIED or RENAMED of a
//     requirement that isn't there, ADDED of one that is (with other text), a name that
//     differs from an existing one only in case or spacing, a MODIFIED block that drops one of
//     the current block's scenarios, MODIFIED or RENAMED in a spec that doesn't exist yet.
//   - Unless pins are off ("sdd": { "pins": false }), each change's base pins match the
//     requirements as the changes archived before it left them.
//
// It does not run `openspec validate` on the result, and it does not judge text OpenSpec would
// write that no delta names (a new spec's Purpose).
//
// The OpenSpec parsers come from --cli-root (default: the checkout this script is in), never
// from <base> or <result>. Last line, on every exit path: `archive-conformance: success|failure|
// not-an-archive-pr`, preceded by `- compared base <sha> with result <sha>` when a comparison
// ran. Every other line starts with `- `.
//
// Exit status: 0 success (or not-an-archive-pr), 1 failure, 2 usage error, 3 internal error.
import { execFileSync } from 'node:child_process'
import { existsSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { readConfig, TRUSTED_ROOT } from './sdd-config.mjs'
import { clean, commit, hashBlock, InternalError, loadPair, loadParser, normaliseText, pinProblems } from './sdd-specs.mjs'

const VERDICT = 'archive-conformance'
const SPECS_DIR = 'openspec/specs'
const CHANGES_DIR = 'openspec/changes'
const ARCHIVE_DIR = `${CHANGES_DIR}/archive`
const MAIN_SPEC = /^openspec\/specs\/(.+)\/spec\.md$/

/**
 * @typedef {import('./sdd-specs.mjs').Parser} Parser
 * @typedef {{
 *   normalizeRequirementName: (name: string) => string,
 *   foldRequirementName: (name: string) => string,
 *   diffScenarioNames: (current: { raw: string }, incoming: { raw: string }) => { missing: string[] },
 *   extractRequirementsSection: (content: string) => { before: string, preamble: string, after: string, bodyBlocks: { name: string, raw: string }[] },
 * }} Names
 * @typedef {{ existed: boolean, outside: string | null, blocks: Map<string, string>, removedAny: boolean }} SpecModel
 */

/** @param {string} text */
function item(text) {
  console.log(`- ${clean(text)}`)
}

/**
 * The name and scenario helpers the merge engine uses, from the same pinned CLI.
 * @param {string} cliRoot
 * @returns {Promise<Names>}
 */
async function loadNames(cliRoot) {
  const file = join(cliRoot, 'node_modules', '@fission-ai', 'openspec', 'dist', 'core', 'parsers', 'requirement-blocks.js')
  let mod
  try {
    mod = await import(pathToFileURL(file).href)
  } catch (error) {
    throw new InternalError(`cannot load the OpenSpec parsers: ${error instanceof Error ? error.message.split('\n')[0] : error}`)
  }
  const names = {
    normalizeRequirementName: mod.normalizeRequirementName,
    foldRequirementName: mod.foldRequirementName,
    diffScenarioNames: mod.diffScenarioNames,
    extractRequirementsSection: mod.extractRequirementsSection,
  }
  if (!Object.values(names).every(x => typeof x === 'function')) {
    throw new InternalError('the pinned OpenSpec CLI\'s parsers changed; this sdd version doesn\'t support it')
  }
  return names
}

/**
 * A main spec as the checker models it: what sits outside the requirement blocks, and the
 * blocks by name. Both normalised.
 * @param {Names} names
 * @param {string | null} text
 * @returns {SpecModel}
 */
function modelOf(names, text) {
  if (text === null) {
    return { existed: false, outside: null, blocks: new Map(), removedAny: false }
  }
  const parts = names.extractRequirementsSection(text)
  const outside = [parts.before, parts.preamble, parts.after].map(normaliseText).join('\n\u0000\n')
  return { existed: true, outside, blocks: new Map(parts.bodyBlocks.map(x => [x.name, normaliseText(x.raw)])), removedAny: false }
}

/** @param {Map<string, string>} blocks @param {Names} names @param {string} name @param {string} [except] */
function nearMiss(blocks, names, name, except) {
  const fold = names.foldRequirementName(name)
  return [...blocks.keys()].find(x => x !== name && x !== except && names.foldRequirementName(x) === fold)
}

/**
 * Applies one delta to a spec model in place, as OpenSpec does. Returns the reasons OpenSpec
 * would refuse it; on any, the model is left part way and the caller stops.
 * @param {Parser} parser
 * @param {Names} names
 * @param {SpecModel} spec
 * @param {string} delta
 * @returns {string[]}
 */
function applyDelta(parser, names, spec, delta) {
  const plan = parser.parseDeltaSpec(delta)
  const norm = names.normalizeRequirementName
  const blocks = spec.blocks
  if (!spec.existed && (plan.modified.length > 0 || plan.renamed.length > 0)) {
    return ['MODIFIED or RENAMED in a spec that does not exist yet']
  }
  for (const r of plan.renamed) {
    const from = norm(r.from)
    const to = norm(r.to)
    if (!blocks.has(from)) {
      if (blocks.has(to) && nearMiss(blocks, names, from, to) === undefined) {
        continue // already renamed
      }
      return [`RENAMED ${from}: not found`]
    }
    if (blocks.has(to) || nearMiss(blocks, names, to, from) !== undefined) {
      return [`RENAMED to ${to}: already exists`]
    }
    const text = /** @type {string} */ (blocks.get(from)).split('\n')
    text[0] = `### Requirement: ${to}`
    blocks.delete(from)
    blocks.set(to, text.join('\n'))
  }
  for (const raw of plan.removed) {
    const name = norm(raw)
    if (!blocks.has(name)) {
      if (spec.existed && nearMiss(blocks, names, name) !== undefined) {
        return [`REMOVED ${name}: not found, but a requirement differing only in case or spacing is`]
      }
      continue // already removed
    }
    blocks.delete(name)
    spec.removedAny = true
  }
  for (const mod of plan.modified) {
    const name = norm(mod.name)
    const current = blocks.get(name)
    if (current === undefined) {
      return [`MODIFIED ${name}: not found`]
    }
    const missing = names.diffScenarioNames({ raw: current }, mod).missing
    if (missing.length > 0) {
      return [`MODIFIED ${name}: drops scenario(s) ${missing.join(', ')}`]
    }
    blocks.set(name, normaliseText(mod.raw))
  }
  for (const add of plan.added) {
    const name = norm(add.name)
    const existing = blocks.get(name)
    if (existing !== undefined) {
      if (existing === normaliseText(add.raw)) {
        continue // already added
      }
      return [`ADDED ${name}: already exists`]
    }
    if (nearMiss(blocks, names, name) !== undefined) {
      return [`ADDED ${name}: a requirement differing only in case or spacing exists`]
    }
    blocks.set(name, normaliseText(add.raw))
  }
  return []
}

/**
 * The change's pins against the models as they are now. Hashes use the normalised block, as
 * `sdd-specs.mjs pin` does.
 * @param {Record<string, Record<string, string | null>>} pins
 * @param {(capability: string) => SpecModel} model
 */
function stale(pins, model) {
  const out = []
  for (const [capability, entries] of Object.entries(pins)) {
    const blocks = model(capability).blocks
    for (const [name, pin] of Object.entries(entries)) {
      const block = blocks.get(name)
      if ((block === undefined ? null : hashBlock(block)) !== pin) {
        out.push(`${capability} / ${name}`)
      }
    }
  }
  return out
}

/**
 * The id of the tree at <rev>:<path>, or null when there is none. (`<rev>:<path>^{tree}` would
 * read `^{tree}` as part of the path.)
 * @param {string} repo @param {string} spec
 */
function treeId(repo, spec) {
  const run = (/** @type {string[]} */ args) => execFileSync('git', args, { cwd: repo, stdio: ['ignore', 'pipe', 'ignore'] })
    .toString('utf8').trim()
  try {
    return run(['cat-file', '-t', spec]) === 'tree' ? run(['rev-parse', '--verify', '--quiet', spec]) : null
  } catch {
    return null
  }
}

/**
 * @param {{ repo: string, cliRoot: string, pins: boolean, changeNames: unknown }} env
 * @param {string} baseRev
 * @param {string} resultRev
 * @returns {Promise<number>}
 */
async function conform(env, baseRev, resultRev) {
  const config = /** @type {ReturnType<typeof readConfig>} */ ({ changeNames: env.changeNames, pins: env.pins })
  const p = loadPair({ repo: env.repo, cliRoot: env.cliRoot, config, parser: () => loadParser(env.cliRoot) }, baseRev, resultRev)
  const compared = `compared base ${p.baseSha} with result ${p.resultSha}`
  if (p.archives.length === 0 && p.unsafe.length === 0) {
    item(compared)
    console.log(`${VERDICT}: not-an-archive-pr`)
    return 0
  }
  /** @type {string[]} */
  const problems = [...p.unsafe]
  /** @type {string[]} */
  const notes = []
  const parser = await loadParser(env.cliRoot)
  const names = await loadNames(env.cliRoot)

  // The archive folders: genuine, once each, moved unchanged.
  const archived = new Map()
  for (const { folder, name } of p.archives) {
    if (!p.baseActive.has(name)) {
      problems.push(`${folder} archives ${name}, which is not an active change on the base`)
    } else if (archived.has(name)) {
      problems.push(`${name} is archived more than once`)
    } else {
      archived.set(name, folder)
    }
  }
  const resultActive = new Set(p.result.activeChanges())
  for (const [name, folder] of archived) {
    if (resultActive.has(name)) {
      problems.push(`${name} is archived but still active`)
    }
    const before = treeId(env.repo, `${p.baseSha}:${CHANGES_DIR}/${name}`)
    const after = treeId(env.repo, `${p.resultSha}:${ARCHIVE_DIR}/${folder}`)
    if (before === null || before !== after) {
      problems.push(`${ARCHIVE_DIR}/${folder} is not ${CHANGES_DIR}/${name} moved unchanged`)
    }
  }

  // Every changed path is accounted for by an archive.
  const order = [...archived.keys()].sort((a, b) => Buffer.compare(Buffer.from(a), Buffer.from(b)))
  const deltas = new Map(order.map(x => [x, p.base.deltas(x)]))
  const touched = new Set(order.flatMap(x => [.../** @type {Map<string, string>} */ (deltas.get(x)).keys()]))
  for (const path of p.files) {
    const spec = MAIN_SPEC.exec(path)
    const inChange = path.startsWith(`${CHANGES_DIR}/`) && !path.startsWith(`${ARCHIVE_DIR}/`)
      ? path.slice(CHANGES_DIR.length + 1).split('/')[0] : null
    const inArchive = path.startsWith(`${ARCHIVE_DIR}/`) ? path.slice(ARCHIVE_DIR.length + 1).split('/')[0] : null
    if (!path.startsWith('openspec/')) {
      problems.push(`changed outside openspec/: ${path}`)
    } else if (spec !== null && touched.has(spec[1])) {
      continue // judged below
    } else if (inChange !== null && archived.has(inChange)) {
      continue
    } else if (inArchive !== null && [...archived.values()].includes(inArchive)) {
      continue
    } else {
      problems.push(`changed, but no archived delta accounts for it: ${path}`)
    }
  }

  // Apply the deltas to the base's main specs, change by change.
  /** @type {Map<string, SpecModel>} */
  const models = new Map()
  const model = (/** @type {string} */ capability) => {
    if (!models.has(capability)) {
      models.set(capability, modelOf(names, p.base.mainSpec(capability)))
    }
    return /** @type {SpecModel} */ (models.get(capability))
  }
  let applied = problems.length === 0
  for (const change of applied ? order : []) {
    const changeDeltas = /** @type {Map<string, string>} */ (deltas.get(change))
    if (env.pins) {
      const read = p.base.pins(change)
      const pinIssues = pinProblems(parser, read, changeDeltas)
      if (pinIssues.length > 0 || read.status !== 'ok') {
        problems.push(...pinIssues.map(x => `${change}: ${x}`))
      } else {
        const file = /** @type {{ pins: Record<string, Record<string, string | null>> }} */ (read.value)
        problems.push(...stale(file.pins, model).map(x => `${change}: ${x} changed since the delta was written`))
      }
    }
    for (const [capability, delta] of changeDeltas) {
      const refused = applyDelta(parser, names, model(capability), delta)
      problems.push(...refused.map(x => `${change}: ${capability}: ${x}`))
    }
    if (problems.length > 0) {
      applied = false
      break
    }
  }

  // Compare the models with the result's main specs.
  for (const capability of applied ? [...touched].sort() : []) {
    const want = model(capability)
    const text = p.result.mainSpec(capability)
    if (text === null) {
      if (want.blocks.size === 0 && want.removedAny) {
        notes.push(`${capability}: every requirement removed and the spec deleted`)
      } else {
        problems.push(`${capability}: main spec missing from the result`)
      }
      continue
    }
    const sections = names.extractRequirementsSection(text)
    const seen = new Set()
    for (const block of sections.bodyBlocks) {
      if (seen.has(block.name)) {
        problems.push(`${capability} / ${block.name}: duplicated requirement name`)
      }
      seen.add(block.name)
    }
    const got = modelOf(names, text)
    for (const [name, block] of want.blocks) {
      const actual = got.blocks.get(name)
      if (actual === undefined) {
        problems.push(`${capability} / ${name}: missing from the result`)
      } else if (actual !== block) {
        problems.push(`${capability} / ${name}: differs from what the deltas give`)
      }
    }
    for (const name of got.blocks.keys()) {
      if (!want.blocks.has(name)) {
        problems.push(`${capability} / ${name}: in the result, but no delta adds it`)
      }
    }
    if (want.existed && got.outside !== want.outside) {
      problems.push(`${capability}: text outside the requirements changed`)
    } else if (!want.existed) {
      notes.push(`${capability}: new spec; its title and Purpose are not checked`)
    }
  }

  notes.forEach(x => item(`note: ${x}`))
  problems.forEach(item)
  item(compared)
  console.log(`${VERDICT}: ${problems.length === 0 ? 'success' : 'failure'}`)
  return problems.length === 0 ? 0 : 1
}

const USAGE = 'usage: sdd-conform.mjs [-C <repo>] --base <rev> --result <rev> [--cli-root <dir>]'

/**
 * @param {string[]} argv
 * @returns {Promise<number>}
 */
export async function main(argv) {
  /** @type {Record<string, string>} */
  const opts = {}
  for (let i = 0; i < argv.length; i++) {
    if (!['-C', '--base', '--result', '--cli-root'].includes(argv[i]) || i + 1 >= argv.length) {
      console.error(USAGE)
      return 2
    }
    opts[argv[i]] = argv[++i]
  }
  if (!opts['--base'] || !opts['--result']) {
    console.error(USAGE)
    return 2
  }
  try {
    const config = readConfig()
    let repo
    try {
      repo = execFileSync('git', ['rev-parse', '--show-toplevel'], { cwd: opts['-C'] ?? '.', stdio: ['ignore', 'pipe', 'ignore'] })
        .toString('utf8').trim()
    } catch {
      throw new InternalError(`${opts['-C'] ?? '.'} is not a git repository`)
    }
    commit(repo, opts['--base'])
    const cliRoot = opts['--cli-root'] ?? TRUSTED_ROOT
    if (!existsSync(join(cliRoot, 'node_modules', '@fission-ai', 'openspec'))) {
      throw new InternalError(`OpenSpec is not installed in ${cliRoot}: run \`npm ci --ignore-scripts\` there first`)
    }
    return await conform({ repo, cliRoot, pins: config.pins, changeNames: config.changeNames }, opts['--base'], opts['--result'])
  } catch (error) {
    const message = error instanceof Error ? error.message.split('\n')[0] : String(error)
    console.error(`sdd-conform: ${message}`)
    item(`reason: ${message}`)
    console.log(`${VERDICT}: failure`)
    return 3
  }
}

function isMain() {
  try {
    return process.argv[1] !== undefined && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
  } catch {
    return false
  }
}

if (isMain()) {
  process.exitCode = await main(process.argv.slice(2))
}
