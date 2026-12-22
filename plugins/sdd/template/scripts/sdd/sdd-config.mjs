// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// The repository's sdd settings: the `sdd` field of its package.json. Every setting is
// optional; an unknown key or a value of the wrong type is an error, so a typo never silently
// turns a check off.
//
//   "sdd": {
//     "tools": ["claude"],          tools OpenSpec generates skills for (`openspec init --tools`)
//     "changeNames": "default",     "default": [A-Za-z0-9][A-Za-z0-9._-]*
//                                   "lowercase": [a-z0-9][a-z0-9-]*, not starting YYYY-MM-DD-
//     "pins": true,                 every active change holds base-pins.json (see sdd-specs.mjs)
//     "statuses": false,            GitHub: CI also posts a commit status per check
//     "specDiffComment": true,      GitHub: CI keeps a PR comment with the main specs' diff
//     "archiveVerdicts": [],        more verdicts /sdd:archive-pr must see as success, each
//                                   { "workflow": ".github/workflows/x.yml", "line": "name" }
//     "autoMerge": true,            /sdd:archive-pr merges a mechanical archive PR itself
//     "host": "github",             "github" or "azure-devops": which CI template sdd-init
//                                   installs, and how /sdd:archive-pr opens and merges PRs
//     "archiveBypassReviewers": false
//                                   Azure DevOps only: /sdd:archive-pr may complete an archive
//                                   PR it verified past a "Minimum number of reviewers" policy
//                                   when that is the only blocking policy not yet met and no
//                                   reviewer voted Reject or Waiting for author
//   }
//
// Some settings belong to one host. `specDiffComment`, `statuses` and `archiveVerdicts` are
// GitHub only (on Azure DevOps the diff goes to the build summary, and the pipeline is required
// in a Build Validation policy instead); `archiveBypassReviewers` is Azure DevOps only. Setting
// one to anything but its default for the other host is an error, never a silent no-op. Each
// is accepted at its default on either host.
//
// The settings always come from the checkout these scripts run from. On GitHub, CI runs the
// base branch's checkout, so they never come from a PR's tree. On Azure DevOps, a PR build runs
// the PR's own checkout and reads the PR's settings (its verdicts are advisory);
// /sdd:archive-pr runs from the default branch's checkout on both.
//
//   node sdd-config.mjs [--root <dir>] <key>   prints one setting: booleans as true/false,
//                                              tools comma-separated, archiveVerdicts one
//                                              `<workflow>\t<line>` per line
//   node sdd-config.mjs [--root <dir>] --json  prints every setting as JSON
//
// Exit status: 0 done, 2 usage error, 3 invalid settings.
import { existsSync, readFileSync, realpathSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

/** The checkout these scripts belong to: <root>/scripts/sdd/. */
export const TRUSTED_ROOT = dirname(dirname(dirname(fileURLToPath(import.meta.url))))

export const DEFAULTS = Object.freeze({
  tools: ['claude'],
  changeNames: 'default',
  pins: true,
  statuses: false,
  specDiffComment: true,
  archiveVerdicts: [],
  autoMerge: true,
  host: 'github',
  archiveBypassReviewers: false,
})

export const HOSTS = Object.freeze(['github', 'azure-devops'])

const TOOL = /^[a-z0-9][a-z0-9-]*$/
const WORKFLOW = /^\.github\/workflows\/[A-Za-z0-9._-]+\.ya?ml$/
const VERDICT_LINE = /^[A-Za-z0-9][A-Za-z0-9._/-]*$/

export class ConfigError extends Error {}

/**
 * Reads and checks the `sdd` settings of a checkout's package.json, filling in defaults.
 * @param {string} [root]
 * @returns {typeof DEFAULTS}
 */
export function readConfig(root = TRUSTED_ROOT) {
  const file = join(root, 'package.json')
  /** @type {Record<string, unknown>} */
  let raw = {}
  if (existsSync(file)) {
    let pkg
    try {
      pkg = JSON.parse(readFileSync(file, 'utf8'))
    } catch (error) {
      throw new ConfigError(`package.json is not valid JSON: ${error instanceof Error ? error.message : error}`)
    }
    if (pkg !== null && typeof pkg === 'object' && 'sdd' in pkg) {
      if (typeof pkg.sdd !== 'object' || pkg.sdd === null || Array.isArray(pkg.sdd)) {
        throw new ConfigError('package.json "sdd" must be an object')
      }
      raw = pkg.sdd
    }
  }
  const config = { ...DEFAULTS }
  for (const [key, value] of Object.entries(raw)) {
    const bad = (/** @type {string} */ want) => new ConfigError(`package.json sdd.${key} must be ${want}`)
    switch (key) {
      case 'tools':
        if (!Array.isArray(value) || value.length === 0 || !value.every(x => typeof x === 'string' && TOOL.test(x))) {
          throw bad('a non-empty array of tool ids such as "claude"')
        }
        config.tools = [...new Set(value)]
        break
      case 'changeNames':
        if (value !== 'default' && value !== 'lowercase') {
          throw bad('"default" or "lowercase"')
        }
        config.changeNames = value
        break
      case 'pins':
      case 'statuses':
      case 'specDiffComment':
      case 'autoMerge':
      case 'archiveBypassReviewers':
        if (typeof value !== 'boolean') {
          throw bad('true or false')
        }
        config[key] = value
        break
      case 'archiveVerdicts':
        if (!Array.isArray(value) || !value.every(x => x !== null && typeof x === 'object'
          && Object.keys(x).sort().join(',') === 'line,workflow'
          && typeof x.workflow === 'string' && WORKFLOW.test(x.workflow)
          && typeof x.line === 'string' && VERDICT_LINE.test(x.line))) {
          throw bad('an array of { "workflow": ".github/workflows/<file>.yml", "line": "<verdict name>" }')
        }
        config.archiveVerdicts = value.map(x => ({ workflow: x.workflow, line: x.line }))
        break
      case 'host':
        if (typeof value !== 'string' || !HOSTS.includes(value)) {
          throw bad(HOSTS.map(x => `"${x}"`).join(' or '))
        }
        config.host = value
        break
      default:
        throw new ConfigError(`package.json sdd.${key} is not an sdd setting`)
    }
  }
  if (config.host === 'azure-devops') {
    if (config.statuses) {
      throw new ConfigError('package.json sdd.statuses is GitHub only: on Azure DevOps, require the sdd-checks pipeline in a Build Validation policy')
    }
    if (config.archiveVerdicts.length > 0) {
      throw new ConfigError('package.json sdd.archiveVerdicts is GitHub only: on Azure DevOps, require each pipeline in a Build Validation policy')
    }
    // Off asks for no diff, which Azure DevOps can't honor: it always writes the build summary.
    if (!config.specDiffComment) {
      throw new ConfigError('package.json sdd.specDiffComment false is GitHub only: on Azure DevOps, the main-spec diff always goes to the build summary')
    }
  } else if (config.archiveBypassReviewers) {
    throw new ConfigError('package.json sdd.archiveBypassReviewers is Azure DevOps only (it needs "host": "azure-devops")')
  }
  return config
}

export const SYMLINK_MODE = '120000'
const SUBMODULE_MODE = '160000'

/**
 * Path → git file mode, from the output of `git ls-tree -r -z`.
 * @param {string} output
 * @returns {Map<string, string>}
 */
export function treeEntries(output) {
  return new Map(output.split('\0').filter(x => x !== '').map(x => [x.slice(x.indexOf('\t') + 1), x.split(' ')[0]]))
}

/** @param {string | undefined} mode a git file mode */
export function isSpecialMode(mode) {
  return mode === SYMLINK_MODE || mode === SUBMODULE_MODE
}

/**
 * Could a disk that ignores case take a name for this one (in lower case)? macOS also takes `ſ`
 * for `s` and the Kelvin sign for `k`: here each as a character, or as its bytes, since some callers
 * read git's output as bytes.
 * @param {string} name
 * @param {string} wanted
 */
const sameOnSomeDisk = (name, wanted) => name.replace(/\u017f|\u00c5\u00bf/g, 's').replace(/\u212a|\u00e2\u0084\u00aa/g, 'k').toLowerCase() === wanted

/** Is this path in openspec/, in any spelling that a disk may take for it? @param {string} path */
export const mayBeInOpenspec = path => sameOnSomeDisk(path.split('/')[0], 'openspec')

/** @param {string} output of a git command with -z @returns {string[]} */
const entriesOf = output => output.split('\0').filter(x => x !== '')
/** The path in an entry of `git ls-tree -z` or `git ls-files -s -z`. @param {string} entry */
const pathOf = entry => entry.slice(entry.indexOf('\t') + 1)
/** Is this entry of `git ls-tree` a folder? @param {string} entry */
const isFolder = entry => entry.split(' ')[1] === 'tree'
/** What is there more than once. @param {string[]} list */
function repeated(list) {
  const seen = new Set()
  return [...new Set(list.filter(x => seen.has(x) || !seen.add(x)))]
}

/**
 * @typedef {{ what: string, name: string }} Flaw a reason to refuse, and the name of what has it
 */

/**
 * The symbolic links and submodules under openspec/. What they hold isn't in the commit, and
 * OpenSpec writes through some links. An unmerged path has an entry for each side; each counts.
 * @param {string[]} entries
 * @returns {Flaw[]}
 */
function links(entries) {
  const found = entries.filter(x => isSpecialMode(x.split(' ')[0])).map(pathOf).filter(x => x === 'openspec' || x.startsWith('openspec/'))
  return [...new Set(found)].sort().map(name => ({ what: 'symbolic link or submodule', name }))
}

/**
 * The files and folders under openspec/ with a control character in their name. Tools print names
 * as they are: with line breaks in one, part of it reads as a line of the tool's own.
 * @param {string[]} paths
 * @returns {Flaw[]}
 */
function controlCharacters(paths) {
  const found = paths.filter(x => x.startsWith('openspec/')).flatMap(x => {
    const parts = x.split('/')
    const at = parts.findIndex(y => /[\x00-\x1f\x7f]/.test(y))
    return at < 0 ? [] : [parts.slice(0, at + 1).join('/')]
  })
  return [...new Set(found)].sort().map(name => ({ what: 'control character in a name', name }))
}

/**
 * The names at the top, other than openspec, that a disk may take for it: what they hold would be
 * checked out into openspec/, unseen by checks that read openspec/ from git.
 * @param {string[]} names
 * @returns {Flaw[]}
 */
function otherSpellings(names) {
  const found = names.filter(x => x !== 'openspec' && sameOnSomeDisk(x, 'openspec'))
  return [...new Set(found)].sort().map(name => ({ what: 'another spelling of openspec/', name }))
}

/**
 * The places in a path under openspec/ where OpenSpec, and these checks, read one fixed name: the
 * index of the part, and the names. Only there: a capability may well be called Archive. Not in
 * the archive, which is history.
 * @param {string[]} parts of the path
 * @returns {[number, string[]][]}
 */
function fixedNames(parts) {
  const last = parts.length - 1
  if (parts[1] === 'specs') {
    return last >= 3 ? [[last, ['spec.md']]] : []
  }
  if (parts[1] !== 'changes') {
    return [[1, ['specs', 'changes']]]
  }
  if (parts[2] === 'archive') {
    return []
  }
  if (parts[3] === 'specs') {
    return last >= 5 ? [[last, ['spec.md']]] : []
  }
  return [[2, ['archive']], [3, ['specs', 'tasks.md', 'base-pins.json']]]
}

/**
 * The same below openspec/: a main spec in openspec/Specs/, say, is one on a disk that ignores case,
 * and no check reads it.
 * @param {string[]} paths
 * @returns {Flaw[]}
 */
function otherSpellingsBelow(paths) {
  /** @type {Map<string, Flaw>} */
  const found = new Map()
  for (const parts of paths.filter(x => x.startsWith('openspec/')).map(x => x.split('/'))) {
    for (const [at, names] of fixedNames(parts)) {
      const part = parts[at]
      const wanted = part === undefined || names.includes(part) ? undefined : names.find(x => sameOnSomeDisk(part, x))
      if (wanted !== undefined) {
        const name = parts.slice(0, at + 1).join('/')
        const folder = at === 1 ? `openspec/${wanted}/` : wanted === 'archive' ? 'openspec/changes/archive/' : `${wanted}/`
        found.set(name, { what: `another spelling of ${wanted.includes('.') ? wanted : folder}`, name })
      }
    }
  }
  return [...found.values()]
}

/**
 * The first entry that comes before one it must follow, if any. Git sorts a folder as if its name
 * ended in a slash, so a listing of sorted folders, each followed by what is in it, is sorted too.
 * Looking for a name, git stops at the first entry that sorts after it.
 * @param {string[]} entries of `git ls-tree`, as bytes
 * @returns {string[]} its path, or nothing
 */
function outOfOrder(entries) {
  const keys = entries.map(x => (isFolder(x) ? `${pathOf(x)}/` : pathOf(x)))
  const at = keys.findIndex((x, i) => i > 0 && x < keys[i - 1])
  return at < 0 ? [] : [pathOf(entries[at])]
}

/**
 * The paths in a listing with its folders whose own folder isn't in it: the name has a slash.
 * @param {string[]} entries of `git ls-tree -r -t`
 * @returns {string[]}
 */
function withoutFolder(entries) {
  const folders = new Set(entries.filter(isFolder).map(pathOf))
  return entries.map(pathOf).filter(x => x.includes('/') && !folders.has(x.slice(0, x.lastIndexOf('/'))))
}

/**
 * The paths that read the same as one before them, though their bytes differ: what isn't valid UTF-8
 * reads as U+FFFD. Checks that read names as text would take the two for one file.
 * @param {string[]} paths as bytes
 * @returns {string[]}
 */
function readTheSame(paths) {
  const seen = new Set()
  return [...new Set(paths)].filter(x => {
    const read = Buffer.from(x, 'latin1').toString('utf8')
    return seen.has(read) || !seen.add(read)
  })
}

/** git arguments that list a commit's top folder, for commitFlaws. @param {string} commit */
export const listTop = commit => ['ls-tree', '-z', '--full-tree', '--end-of-options', commit]
/** git arguments that list its openspec/, folders included, for commitFlaws. @param {string} commit */
export const listOpenspec = commit => ['ls-tree', '-r', '-t', '-z', '--full-tree', '--end-of-options', commit, 'openspec']

/**
 * Why a commit's openspec/ can't be checked or archived as it is; none when it can. Git itself
 * never writes the malformed ones, and not every server refuses them. Of two entries with one
 * name, a checkout gets the files of the last, while git reads the first; and `git ls-tree <commit>
 * openspec` shows nothing of an openspec that is out of order, which a checkout has. So `under` is
 * complete only when `top` has no flaw.
 * @param {string} top of `git <listTop>`, read as bytes (latin1), which is how git sorts
 * @param {string} [under] of `git <listOpenspec>`, also as bytes
 * @returns {Flaw[]}
 */
export function commitFlaws(top, under = '') {
  const atTop = entriesOf(top)
  const names = atTop.map(pathOf)
  const entries = entriesOf(under)
  const paths = entries.map(pathOf)
  const inside = paths.filter(x => x.startsWith('openspec/'))
  const slashed = new Set([...names.filter(x => x.includes('/')), ...withoutFolder(entries)])
  const twice = new Set([...repeated(names), ...repeated(inside)])
  return [
    ...[...slashed].map(name => ({ what: 'malformed commit, a name with a slash', name })),
    ...[...twice].map(name => ({ what: 'malformed commit, two entries with one name', name })),
    ...[...outOfOrder(atTop), ...outOfOrder(entries)].map(name => ({ what: "malformed commit, names out of git's order", name })),
    ...readTheSame(inside).map(name => ({ what: 'two names that read the same', name })),
    ...controlCharacters(paths),
    ...otherSpellings(names),
    ...otherSpellingsBelow(paths),
    ...links(entries),
  ]
}

/**
 * The same for the index.
 * @param {string} output of `git ls-files -s -z`
 * @returns {Flaw[]}
 */
export function indexFlaws(output) {
  const entries = entriesOf(output)
  const paths = entries.map(pathOf)
  return [...controlCharacters(paths), ...otherSpellings(paths.map(x => x.split('/')[0])), ...otherSpellingsBelow(paths), ...links(entries)]
}

/**
 * Does the commit track node_modules/, in any spelling that a disk may take for it?
 * @param {string} top of `git <listTop>`
 */
export function tracksNodeModules(top) {
  return entriesOf(top).some(x => sameOnSomeDisk(pathOf(x), 'node_modules'))
}

const DATE_PREFIX = /^[0-9]{4}-[0-9]{2}-[0-9]{2}-/

/**
 * Does the folder name start with a real calendar date, YYYY-MM-DD-, as OpenSpec names an
 * archive folder? DATE_PREFIX alone would take 9999-99-99-.
 * @param {string} folder
 * @returns {boolean}
 */
export function isDatedFolder(folder) {
  if (!DATE_PREFIX.test(folder)) {
    return false
  }
  const [y, m, d] = folder.slice(0, 10).split('-').map(Number)
  const date = new Date(Date.UTC(y, m - 1, d))
  return date.getUTCFullYear() === y && date.getUTCMonth() === m - 1 && date.getUTCDate() === d
}

/**
 * Whether a change folder name is safe, and allowed by the repository's rule.
 * @param {string} name
 * @param {'default' | 'lowercase'} rule
 * @returns {boolean}
 */
export function isValidChangeName(name, rule) {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(name)) {
    return false
  }
  return rule !== 'lowercase' || (/^[a-z0-9][a-z0-9-]*$/.test(name) && !DATE_PREFIX.test(name))
}

/**
 * The change an archive folder the base doesn't have archives, or null if it isn't an archive
 * folder of a valid change name. OpenSpec keeps a change name that already starts with a date
 * as the whole folder name, so a folder equal to an active change on the base is that change.
 * @param {string} folder
 * @param {Set<string>} baseActive
 * @param {'default' | 'lowercase'} rule
 * @returns {string | null}
 */
export function archivedChangeName(folder, baseActive, rule) {
  if (baseActive.has(folder) && isValidChangeName(folder, rule)) {
    return folder
  }
  if (!isDatedFolder(folder)) {
    return null
  }
  const name = folder.slice(11)
  return isValidChangeName(name, rule) ? name : null
}

function isMain() {
  try {
    return process.argv[1] !== undefined && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href
  } catch {
    return false
  }
}

/**
 * The command line: its exit status, its lines written with io.out and io.err (default: the
 * process's own streams).
 * @param {string[]} argv
 * @param {{ out: (line: string) => void, err: (line: string) => void }} [io]
 * @returns {number}
 */
export function run(argv, io = { out: x => console.log(x), err: x => console.error(x) }) {
  const args = [...argv]
  let root = TRUSTED_ROOT
  if (args[0] === '--root') {
    if (args.length < 2) {
      args.length = 0
    } else {
      root = args[1]
      args.splice(0, 2)
    }
  }
  if (args.length !== 1 || !(args[0] === '--json' || args[0] in DEFAULTS)) {
    io.err(`usage: sdd-config.mjs [--root <dir>] <${Object.keys(DEFAULTS).join('|')}|--json>`)
    return 2
  }
  let config
  try {
    config = readConfig(root)
  } catch (error) {
    io.err(`sdd-config: ${error instanceof Error ? error.message : error}`)
    return 3
  }
  const key = args[0]
  if (key === '--json') {
    io.out(JSON.stringify(config, null, 2))
  } else if (key === 'tools') {
    io.out(config.tools.join(','))
  } else if (key === 'archiveVerdicts') {
    for (const x of config.archiveVerdicts) {
      io.out(`${x.workflow}\t${x.line}`)
    }
  } else {
    io.out(String(config[/** @type {keyof typeof DEFAULTS} */ (key)]))
  }
  return 0
}

if (isMain()) {
  process.exitCode = run(process.argv.slice(2))
}
