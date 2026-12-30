// Pushes the current branch and creates a pull request on GitHub or Azure DevOps. Called by
// craft-pr.md after crafting the title and description.
//
//   node create-pr.mjs --title "PR title" --body-file /tmp/body.md [--base <branch>] [--draft]
//     [--skip-dirty-check] [--accept-open-tasks] [--images-checked] [--attach <label> <file>]...
//
// --attach names a local image for the text `_Attach: <label>_` in the body. On GitHub, when the
// installed gh can upload (2.103.0 or later), that text becomes the image. For each image that did
// not get into the PR, the script prints one line once the PR exists:
//   ATTACH_BY_HAND=<label>|<file>
// Its place in the description then still has that text, or, when an upload failed halfway, a
// broken image.
//
// Exit codes:
//   0 — PR created
//   1 — Error (a bad argument, a failed check, push or PR creation)
//   2 — Uncommitted changes (re-run with --skip-dirty-check to proceed)
//   3 — Spec-driven workflow rule broken (SDD_BLOCK from sdd-pr.sh); no override
//   4 — The OpenSpec change has unticked tasks that give no reason (` - not done: <reason>` after
//       the task text); re-run with --accept-open-tasks to proceed. Checked before exit 2, so a
//       re-run after exit 4 can still stop at exit 2.
//   5 — The push would publish images nobody has confirmed as safe, one
//       BRANCH_IMAGE=<path>|<copy to look at> line each (see branch-images.mjs), or they could not
//       be listed. Re-run with --images-checked once every one has been looked at.
//
// On a spec-driven branch (see sdd-pr.sh) the PR's committed content is checked against the
// workflow's rules before anything is pushed. If the check itself cannot run (base not fetchable,
// script missing or failing before it found a broken rule), a warning is printed and the PR is
// created as before: a detection failure never blocks.
//
// The body file is deleted at the end, except when the caller can run again with it: exits 2 to 5,
// and exit 1 for a bad argument.
import { spawnSync } from 'node:child_process'
import { accessSync, constants, copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, extname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { call, callScript } from './tools.mjs'

const HERE = dirname(fileURLToPath(import.meta.url))
const NO_SUCH_REF = 2
const NOT_FOUND = 127
/** What gh refuses: one such file stops the whole upload. */
const MAX_UPLOAD_BYTES = 10_000_000
const MAX_UPLOADS = 50
const UPLOADABLE = /^\.(png|jpe?g|gif|webp|svg)$/i
const [ERROR, DIRTY, RULE_BROKEN, OPEN_TASKS, IMAGES_UNCHECKED] = [1, 2, 3, 4, 5]

/** Ends the script with this exit code and these lines on stderr. */
class Stop extends Error {
  /** @param {number} code @param {string[]} lines */
  constructor(code, ...lines) {
    super(lines.join('\n'))
    this.code = code
  }
}

/** @param {string} text */
const warn = text => console.error(`Warning: ${text}`)
/** The values of a script's KEY=value lines. @param {string} output @param {string} key */
const valuesOf = (output, key) => output.split(/\r?\n/).filter(x => x.startsWith(`${key}=`)).map(x => x.slice(key.length + 1))
/** @param {string} text */
const indented = text => text.trimEnd().split(/\r?\n/).map(x => `  ${x}`).join('\n')
/** @param {string} name @param {string[]} args */
const succeeds = (name, ...args) => call(name, args, { stdout: 'ignore', stderr: 'ignore' }).status === 0

// ── Arguments ──

function parseArguments() {
  const options = { title: '', bodyFile: '', base: 'main', draft: false, skipDirtyCheck: false, acceptOpenTasks: false, imagesChecked: false }
  /** `copy` is the name of the uploaded copy, or empty while the user has to attach the image. @type {{ label: string, file: string, copy: string }[]} */
  const images = []
  const args = process.argv.slice(2)
  const value = (/** @type {string} */ flag) => {
    const next = args.shift()
    if (next === undefined) {
      throw new Stop(ERROR, `Error: ${flag} needs a value.`)
    }
    return next
  }
  while (args.length > 0) {
    const flag = /** @type {string} */ (args.shift())
    switch (flag) {
      case '--title': options.title = value(flag); break
      case '--body-file': options.bodyFile = value(flag); break
      case '--base': options.base = value(flag); break
      case '--draft': options.draft = true; break
      case '--skip-dirty-check': options.skipDirtyCheck = true; break
      case '--accept-open-tasks': options.acceptOpenTasks = true; break
      case '--images-checked': options.imagesChecked = true; break
      case '--attach': {
        const [label, file] = args.splice(0, 2)
        if (file === undefined) {
          throw new Stop(ERROR, 'Error: --attach needs a label and a file.')
        }
        images.push({ label, file, copy: '' })
        break
      }
      default: throw new Stop(ERROR, `Error: Unknown argument: ${flag}`)
    }
  }
  if (options.title === '') {
    throw new Stop(ERROR, 'Error: --title is required.')
  }
  if (options.bodyFile === '') {
    throw new Stop(ERROR, 'Error: --body-file is required.')
  }
  if (!isFile(options.bodyFile)) {
    throw new Stop(ERROR, `Error: Body file not found: ${options.bodyFile}`)
  }
  images.forEach((x, i) => {
    const problem = !/^[A-Za-z0-9 -]+$/.test(x.label) ? `--attach label '${x.label}' may have only letters, digits, spaces and hyphens.`
      : !isFile(x.file) || !isReadable(x.file) ? `--attach file not found or not readable: ${x.file}`
      : images.findIndex(y => y.label === x.label) < i ? `two --attach images are labeled '${x.label}'.`
      : undefined
    if (problem !== undefined) {
      throw new Stop(ERROR, `Error: ${problem}`, `Body file preserved at: ${options.bodyFile}`)
    }
  })
  return { ...options, images }
}

/** @param {string} path */
const isFile = path => statSync(path, { throwIfNoEntry: false })?.isFile() ?? false

/** @param {string} path */
function isReadable(path) {
  try {
    accessSync(path, constants.R_OK)
    return true
  } catch {
    return false
  }
}

/** @typedef {ReturnType<typeof parseArguments>} Options */

// ── Checks, all before anything is pushed ──

function findPlatform() {
  const { status, stdout } = call('git', ['remote', 'get-url', 'origin'], { stderr: 'ignore' })
  const url = stdout.trim()
  if (status !== 0) {
    throw new Stop(ERROR, "Error: No 'origin' remote found.")
  }
  if (url.includes('github.com')) {
    return 'github'
  }
  if (url.includes('dev.azure.com') || url.includes('visualstudio.com')) {
    return 'azdo'
  }
  throw new Stop(ERROR, `Error: Could not determine hosting platform from remote URL: ${masked(url)}`, 'PR creation is supported for GitHub and Azure DevOps.')
}

/** Without any user:password@ in a URL. @param {string} text */
const masked = text => text.replace(/:\/\/[^/@\s]*@/g, '://***@')

/** @param {string} base */
function findBranch(base) {
  const branch = call('git', ['branch', '--show-current']).stdout.trim()
  if (branch === '') {
    throw new Stop(ERROR, 'Error: Detached HEAD state. Check out a branch before creating a PR.')
  }
  if (branch === 'main' || branch === 'master') {
    throw new Stop(ERROR, `Error: Refusing to push to '${branch}'. Create a feature branch first.`)
  }
  if (branch === base) {
    throw new Stop(ERROR, `Error: Current branch ('${branch}') is the same as the base branch. Check out a different branch before creating a PR.`)
  }
  return branch
}

/** @param {string} base */
function checkBaseExists(base) {
  const { status, stderr } = call('git', ['ls-remote', '--exit-code', '--heads', 'origin', base], { stderr: 'pipe' })
  if (status === NO_SUCH_REF) {
    throw new Stop(ERROR, `Error: Base branch '${base}' does not exist on 'origin'.`, 'Verify the branch name or push it to the remote first.')
  }
  if (status !== 0) {
    throw new Stop(ERROR, `Error: Could not verify base branch '${base}' on 'origin' (git ls-remote exit ${status}):`, masked(stderr.trimEnd()))
  }
}

/** Runs before the CLI checks, so it needs no gh or az and no network beyond the base fetch. @param {Options} options */
function checkSpecRules({ base, acceptOpenTasks, bodyFile }) {
  const script = join(HERE, 'sdd-pr.sh')
  if (!existsSync(script)) {
    warn('sdd-pr.sh not found next to create-pr.mjs; spec-driven checks skipped.')
    return
  }
  const fetch = call('git', ['fetch', '-q', 'origin', `+refs/heads/${base}:refs/remotes/origin/${base}`], { stderr: 'pipe' })
  if (fetch.status !== 0) {
    warn(`could not fetch '${base}' from origin; spec-driven checks skipped:\n${indented(masked(fetch.stderr))}`)
    return
  }
  // It judges HEAD's commits only, which is what gets pushed. Its SDD_BLOCK is honoured even when it
  // later fails: a rule already found broken is not "could not check".
  const { status, stdout } = callScript(script, ['--base', `refs/remotes/origin/${base}`])
  const [block] = valuesOf(stdout, 'SDD_BLOCK')
  if (block) {
    throw new Stop(RULE_BROKEN, `Error: this branch breaks the spec-driven workflow's rules (${block}); no PR was created.`,
      ...valuesOf(stdout, 'SDD_BLOCK_MSG').map(x => `  - ${x}`), `Body file preserved at: ${bodyFile}`)
  }
  if (status !== 0) {
    warn(`spec-driven checks could not run (sdd-pr.sh exit ${status}); skipped.`)
    return
  }
  const open = valuesOf(stdout, 'SDD_OPEN_TASK')
  if (open.length > 0 && !acceptOpenTasks) {
    throw new Stop(OPEN_TASKS, 'Warning: the OpenSpec change has unticked tasks that give no reason:', ...open.map(x => `  - ${x.replace('|', ': ')}`),
      'Tick each one, or say why on its line (`- [ ] 4.1 ... - not done: <reason>`),', 'then commit; or re-run with --accept-open-tasks to open the PR anyway.',
      `Body file preserved at: ${bodyFile}`)
  }
}

/** @param {string} branch @param {string} base */
function checkGitHub(branch, base) {
  const { status } = call('gh', ['auth', 'status'], { stdout: 'ignore', stderr: 'ignore' })
  if (status === NOT_FOUND) {
    throw new Stop(ERROR, 'Error: GitHub CLI (gh) is required to create PRs on GitHub. Install from https://cli.github.com')
  }
  if (status !== 0) {
    throw new Stop(ERROR, "Error: Not authenticated with GitHub CLI. Run 'gh auth login'.")
  }
  const existing = call('gh', ['pr', 'list', '--head', branch, '--base', base, '--state', 'open', '--json', 'url', '--jq', '.[0].url'], { stderr: 'ignore' })
  if (existing.status === 0 && existing.stdout.trim() !== '') {
    throw new Stop(ERROR, `Error: A PR already exists for this branch: ${existing.stdout.trim()}`, "Use 'gh pr edit' to update it.")
  }
}

/** @param {string} branch @param {string} base */
function checkAzure(branch, base) {
  const { status } = call('az', ['extension', 'show', '--name', 'azure-devops', '-o', 'none'], { stdout: 'ignore', stderr: 'ignore' })
  if (status === NOT_FOUND) {
    throw new Stop(ERROR, 'Error: Azure CLI (az) is required to create PRs on Azure DevOps. Install from https://learn.microsoft.com/en-us/cli/azure/install-azure-cli')
  }
  if (status !== 0) {
    throw new Stop(ERROR, "Error: azure-devops extension missing. Run 'az extension add --name azure-devops'.")
  }
  if (!succeeds('az', 'account', 'show')) {
    throw new Stop(ERROR, "Error: Not logged in to Azure CLI. Run 'az login'.")
  }
  const existing = call('az', ['repos', 'pr', 'list', '--detect', '--source-branch', branch, '--target-branch', base, '--status', 'active', '--query', '[0].pullRequestId', '-o', 'tsv'], { stderr: 'ignore' })
  const id = existing.stdout.trim()
  if (existing.status === 0 && id !== '') {
    throw new Stop(ERROR, `Error: A PR already exists for this branch (ID: ${id}).`, `Use 'az repos pr update --id ${id}' to update it.`)
  }
}

/** Unlike the spec-driven check, this one blocks when it cannot run: a pushed secret cannot be taken back. @param {Options} options */
function checkImages({ base, bodyFile }) {
  const { status, stdout } = spawnSync(process.execPath, [join(HERE, 'branch-images.mjs'), '--base', `refs/remotes/origin/${base}`], { stdio: ['ignore', 'pipe', 'inherit'], encoding: 'utf8' })
  if (status === 0 && stdout === '') {
    return
  }
  process.stdout.write(stdout ?? '')
  throw new Stop(IMAGES_UNCHECKED, ...(status === 0 ? [] : [`Warning: the images in this branch's commits could not be listed (branch-images.mjs exit ${status}).`]),
    "Pushing publishes every image in the branch's commits. Check them, then re-run with --images-checked.", `Body file preserved at: ${bodyFile}`)
}

// ── Creating the PR ──

/** @param {Options['images']} images */
function printByHand(images) {
  images.filter(x => x.copy === '').forEach(x => console.log(`ATTACH_BY_HAND=${x.label}|${x.file}`))
}

/**
 * Writes body.md to a new folder, where each image gh can take is a reference to a copy beside it.
 * Copies, because gh refuses the same file twice, and so that no local path reaches the body.
 * @param {Options} options @returns {string | undefined} the folder, or undefined when there is nothing to upload
 */
function prepareUploads({ images, bodyFile }) {
  // gh 2.99.0 to 2.102.1 also have --attach, but look for the body's images in the current folder,
  // find none, and still report success. The help text has these words since 2.103.0, which looks
  // beside the body file.
  const help = images.length > 0 ? call('gh', ['pr', 'create', '--help'], { stderr: 'ignore' }) : undefined
  if (help?.status !== 0 || !help.stdout.includes('--attach') || !help.stdout.includes('relative to its directory')) {
    return undefined
  }
  const folder = mkdtempSync(join(tmpdir(), 'craft-pr-upload-'))
  let body = readFileSync(bodyFile, 'utf8')
  images.forEach((image, i) => {
    const place = `_Attach: ${image.label}_`
    const size = statSync(image.file).size
    // An image the body doesn't mention would land at its end.
    if (!UPLOADABLE.test(extname(image.file)) || size === 0 || size > MAX_UPLOAD_BYTES || !body.includes(place) || images.filter(x => x.copy !== '').length >= MAX_UPLOADS) {
      return
    }
    const copy = `image-${i}${extname(image.file).toLowerCase()}`
    copyFileSync(image.file, join(folder, copy))
    image.copy = copy
    body = body.replaceAll(place, () => `![${image.label}](./${copy})`)
  })
  writeFileSync(join(folder, 'body.md'), body)
  return folder
}

/** @param {Options} options */
function createOnGitHub(options) {
  const { images } = options
  const create = ['pr', 'create', '--base', options.base, '--title', options.title, ...(options.draft ? ['--draft'] : [])]
  /** @type {string | undefined} */
  let folder
  try {
    folder = prepareUploads(options)
  } catch (error) {
    warn(`the images could not be prepared for upload: ${error instanceof Error ? error.message : error}`)
    images.forEach(x => { x.copy = '' })
  }
  try {
    const uploads = images.filter(x => x.copy !== '')
    if (folder !== undefined && uploads.length > 0) {
      const from = folder
      const { status, stdout } = call('gh', [...create, '--body-file', join(from, 'body.md'), ...uploads.flatMap(x => ['--attach', join(from, x.copy)])])
      const url = stdout.trim()
      // gh prints the PR's URL whenever it created one, even when an upload failed on the way.
      if (url !== '') {
        console.log(url)
        if (status !== 0) {
          warn("the PR was created, but not every image uploaded; gh's message above says why.")
          // A reference that is still in the PR's description did not upload. When the description
          // can't be read, none counts.
          const sent = call('gh', ['pr', 'view', url, '--json', 'body', '--jq', '.body'])
          uploads.filter(x => sent.status !== 0 || sent.stdout.includes(`(./${x.copy})`)).forEach(x => { x.copy = '' })
        }
        return
      }
      warn('gh could not create the PR with its images (its message is above); creating it without them.')
      images.forEach(x => { x.copy = '' })
    }
    if (call('gh', [...create, '--body-file', options.bodyFile], { stdout: 'inherit' }).status !== 0) {
      throw new Stop(ERROR, 'Error: PR creation failed.')
    }
  } finally {
    if (folder !== undefined) {
      rmSync(folder, { recursive: true, force: true })
    }
  }
}

/** @param {Options} options */
function createOnAzure({ base, title, draft, bodyFile, images }) {
  const create = ['repos', 'pr', 'create', '--detect', '--target-branch', base, '--title', title, ...(draft ? ['--draft', 'true'] : [])]
  // Falls back to creating first and setting the description afterwards, e.g. when it is too long.
  const first = call('az', [...create, '--description', `@${bodyFile}`], { stdout: 'inherit', stderr: 'pipe' })
  if (first.status === 0) {
    return
  }
  console.error('Retrying with description update strategy...')
  const second = call('az', [...create, '--description', 'See PR body', '--query', 'pullRequestId', '-o', 'tsv'])
  if (second.status !== 0) {
    throw new Stop(ERROR, 'Error: PR creation failed. Original error:', first.stderr.trimEnd())
  }
  const id = second.stdout.trim()
  if (call('az', ['repos', 'pr', 'update', '--id', id, '--detect', '--description', `@${bodyFile}`], { stdout: 'inherit' }).status !== 0) {
    printByHand(images)
    throw new Stop(ERROR, `Warning: PR created (ID: ${id}) but description could not be set.`, `Update manually: az repos pr update --id ${id}`, first.stderr.trimEnd())
  }
  const shown = call('az', ['repos', 'pr', 'show', '--id', id, '--detect', '--query', 'url', '-o', 'tsv'], { stderr: 'ignore' })
  console.log(`PR created: ${shown.status === 0 ? shown.stdout.trim() : `ID ${id}`}`)
}

/** @param {Options} options */
function createPullRequest(options) {
  const { base } = options
  const platform = findPlatform()
  const branch = findBranch(base)
  checkBaseExists(base)
  checkSpecRules(options)
  if (platform === 'github') {
    checkGitHub(branch, base)
  } else {
    checkAzure(branch, base)
  }
  if (!options.skipDirtyCheck && call('git', ['status', '--porcelain']).stdout !== '') {
    throw new Stop(DIRTY, 'Warning: Uncommitted changes detected. These will not be included in the PR.', `Body file preserved at: ${options.bodyFile}`)
  }
  if (!options.imagesChecked) {
    checkImages(options)
  }
  console.log(`Pushing ${branch} to origin...`)
  if (call('git', ['push', '-u', 'origin', 'HEAD'], { stdout: 'inherit' }).status !== 0) {
    throw new Stop(ERROR, 'Error: Push failed.')
  }
  if (platform === 'github') {
    createOnGitHub(options)
  } else {
    createOnAzure(options)
  }
  printByHand(options.images)
}

/** Runs this and returns the exit code it asks for. @param {() => void} work */
function exitCodeOf(work) {
  try {
    work()
    return 0
  } catch (error) {
    console.error(error instanceof Stop ? error.message : error)
    return error instanceof Stop ? error.code : ERROR
  }
}

function main() {
  /** @type {Options | undefined} */
  let options
  const badArguments = exitCodeOf(() => { options = parseArguments() })
  if (options === undefined) {
    return badArguments
  }
  const { bodyFile } = options
  const code = exitCodeOf(() => createPullRequest(/** @type {Options} */ (options)))
  if (code < DIRTY) {
    rmSync(bodyFile, { force: true })
  }
  return code
}

process.exitCode = main()
