// Unit tests for image-ref.mjs and branch-images.mjs: node plugins/craft-pr/scripts/test_images.mjs
// Offline, against real local repositories. CI runs them on Windows too.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { after, test } from 'node:test'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const BASE = 'refs/remotes/origin/main'
const FAILED = 1
const USAGE = 2
const IS_WINDOWS = process.platform === 'win32'
// Not through realpath: on macOS this goes through a link, and on a CI Windows a short name.
const temp = mkdtempSync(join(tmpdir(), 'craft-pr-test-'))
after(() => rmSync(temp, { recursive: true, force: true }))
const scratch = join(temp, 'scratch')
mkdirSync(scratch)

/** @param {string} folder @param {string[]} args */
function git(folder, ...args) {
  const run = spawnSync('git', ['-c', 'user.name=Test', '-c', 'user.email=test@example.com', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args], { cwd: folder, encoding: 'utf8' })
  assert.equal(run.status, 0, `git ${args.join(' ')}: ${run.stderr}`)
  return run.stdout.trim()
}

/** @param {string} folder @param {Record<string, string>} files */
function write(folder, files) {
  for (const [name, text] of Object.entries(files)) {
    mkdirSync(dirname(join(folder, name)), { recursive: true })
    writeFileSync(join(folder, name), text)
  }
}

/** @param {string} folder @param {string} message @param {Record<string, string>} [files] */
function commit(folder, message, files = {}) {
  write(folder, files)
  git(folder, 'add', '-A')
  git(folder, 'commit', '-q', '-m', message)
}

/** A repository on a new branch, whose base has these files. lfs.png goes through a filter that stands in for Git LFS: what is stored is not what is shown. @param {string} name @param {Record<string, string>} files */
function repository(name, files) {
  const folder = join(temp, name)
  mkdirSync(folder)
  git(folder, 'init', '-q', '-b', 'main')
  git(folder, 'config', 'core.autocrlf', 'false')
  git(folder, 'config', 'filter.fake.clean', 'sed s/^image/pointer/')
  git(folder, 'config', 'filter.fake.smudge', 'sed s/^pointer/image/')
  commit(folder, 'base', { '.gitattributes': 'lfs.png filter=fake\n', ...files })
  git(folder, 'update-ref', BASE, 'HEAD')
  git(folder, 'checkout', '-q', '-b', 'feature')
  return folder
}

/** @param {string} script @param {string} cwd @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
function runScript(script, cwd, args, env = {}) {
  return spawnSync(process.execPath, [join(HERE, script), ...args], { cwd, encoding: 'utf8', env: { ...process.env, TMPDIR: scratch, TEMP: scratch, TMP: scratch, ...env } })
}

/** Each image's lines as an object, with `text` for what FILE holds. @param {string} cwd @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
function imageRef(cwd, args, env) {
  const { status, stdout, stderr } = runScript('image-ref.mjs', cwd, ['--base', BASE, ...args], env)
  assert.equal(status, 0, stderr)
  return stdout.split(/^ITEM=\d+\n/m).slice(1).map(x => {
    /** @type {Record<string, string>} */
    const item = Object.fromEntries(x.trim().split('\n').map(y => [y.slice(0, y.indexOf('=')), y.slice(y.indexOf('=') + 1)]))
    return item.FILE === undefined ? item : { IMAGE: item.IMAGE, text: readFileSync(item.FILE, 'utf8') }
  })
}

const file = (/** @type {string} */ text) => ({ IMAGE: 'file', text })
const missing = { IMAGE: 'missing' }
const invalid = { IMAGE: 'invalid' }

const work = repository('work', { 'Shots/Home.png': 'old', 'gone/deep/away.png': 'deleted', 'Shots/[a].png': 'old glob', 'lfs.png': 'image old' })
rmSync(join(work, 'gone'), { recursive: true })
commit(work, 'change', { 'Shots/Home.png': 'new', 'Shots/[a].png': 'new glob', 'lfs.png': 'image new', "Shots/It's (1)#é.png": 'odd name' })
write(work, { 'Shots/loose.png': 'loose' })
write(temp, { 'outside.png': 'outside' })
const outside = join(temp, 'outside.png')

test('imageRef_BadArguments_ExitsWithUsage', () => {
  for (const args of [[], ['--after', 'a.png'], ['--base', BASE], ['--base', BASE, '--after'], ['--base', BASE, 'a.png', 'b.png'], ['--base', BASE, '--after', '']]) {
    assert.equal(runScript('image-ref.mjs', work, args).status, USAGE, args.join(' '))
  }
})

test('imageRef_UnknownBaseOrNoRepository_Fails', () => {
  assert.equal(runScript('image-ref.mjs', work, ['--base', 'refs/heads/nope', '--before', 'Shots/Home.png']).status, FAILED)
  assert.equal(runScript('image-ref.mjs', temp, ['--base', BASE, '--before', 'outside.png'], { GIT_CEILING_DIRECTORIES: dirname(temp) }).status, FAILED)
})

test('imageRef_Before_GivesTheVersionWhereTheBranchStarted', () => {
  const items = imageRef(work, ['--before', 'Shots/Home.png', '--before', 'gone/deep/away.png', '--before', 'Shots/[a].png', '--before', 'lfs.png'])
  assert.deepEqual(items, [file('old'), file('deleted'), file('old glob'), file('image old')])
})

test('imageRef_BeforeWithoutAnOldVersion_GivesTheFileItself', () => {
  assert.deepEqual(imageRef(work, ['--before', 'Shots/loose.png', '--before', outside, '--before', 'none.png']), [file('loose'), file('outside'), missing])
})

test('imageRef_After_GivesTheFileOnDisk', () => {
  const items = imageRef(work, ['--after', 'Shots/Home.png', '--after', "Shots/It's (1)#é.png", '--after', outside, '--after', 'gone/deep/away.png', '--after', 'Shots'])
  assert.deepEqual(items, [file('new'), file('odd name'), file('outside'), missing, missing])
})

test('imageRef_EveryWayToWriteAPath_FindsTheOldVersion', () => {
  const home = join(work, 'Shots', 'Home.png')
  const items = imageRef(join(work, 'Shots'), ['--before', home, '--before', 'Home.png', '--before', '../Shots/./Home.png'])
  assert.deepEqual(items, [file('old'), file('old'), file('old')])
  assert.deepEqual(imageRef(join(work, 'Shots'), ['--before', join(work, 'gone', 'deep', 'away.png'), '--before', '../gone/deep/away.png']), [file('deleted'), file('deleted')])
  assert.deepEqual(imageRef(work, ['--before', '~/Shots/Home.png'], { HOME: work, USERPROFILE: work }), [file('old')])
})

test('imageRef_AnotherLetterCase_FindsTheOldVersion', t => {
  if (!existsSync(join(work, 'shots', 'home.PNG'))) {
    t.skip('this file system minds letter case')
    return
  }
  assert.deepEqual(imageRef(work, ['--before', 'shots/home.PNG', '--before', join(work, 'SHOTS', 'home.png'), '--before', 'GONE/deep/Away.png']), [file('old'), file('old'), file('deleted')])
})

test('imageRef_WindowsPathForms_FindTheOldVersion', { skip: !IS_WINDOWS }, () => {
  const slashes = join(work, 'Shots', 'Home.png').replaceAll('\\', '/')
  const items = imageRef(work, ['--before', slashes, '--before', slashes.replace(/^([a-z]):/i, (_, x) => `/${x.toLowerCase()}`), '--before', 'Shots\\Home.png'])
  assert.deepEqual(items, [file('old'), file('old'), file('old')])
})

test('imageRef_ThroughALink_FindsTheOldVersion', t => {
  try {
    symlinkSync(work, join(temp, 'link'), 'junction')
  } catch {
    t.skip('links are not allowed here')
    return
  }
  assert.deepEqual(imageRef(work, ['--before', join(temp, 'link', 'Shots', 'Home.png'), '--before', join(temp, 'link', 'gone', 'deep', 'away.png')]), [file('old'), file('deleted')])
})

const GITHUB = 'https://github.com/contoso/app'

test('imageRef_GitHubImage_IsEmbedded', () => {
  const urls = [`${GITHUB}/blob/main/a.PNG`, `${GITHUB}/blob/main/a.png?raw=true`, 'https://GitHub.com/user-attachments/assets/0a1b']
  assert.deepEqual(imageRef(work, urls.flatMap(x => ['--after', x])), [
    { IMAGE: 'embed', URL: `${GITHUB}/blob/main/a.PNG?raw=true` },
    { IMAGE: 'embed', URL: `${GITHUB}/blob/main/a.png?raw=true` },
    { IMAGE: 'embed', URL: 'https://github.com/user-attachments/assets/0a1b' },
  ])
})

test('imageRef_AnyOtherAddress_IsALink', () => {
  const urls = [`${GITHUB}/blob/main/a.txt`, 'https://img.example.com/a.png', 'https://github.com.evil.example/o/r/blob/main/a.png', 'https://img.example.com/a(1)|.png', 'http://localhost:3000/a.png']
  assert.deepEqual(imageRef(work, urls.flatMap(x => ['--after', x])), [
    ...urls.slice(0, 3).map(x => ({ IMAGE: 'link', URL: x })),
    { IMAGE: 'link', URL: 'https://img.example.com/a%281%29%7C.png' },
    { IMAGE: 'link', URL: urls[4] },
  ])
})

test('imageRef_PartsThatCanHoldAToken_AreRemovedAndReported', () => {
  const urls = ['https://h.example.com/a.png?sig=SECRET', 'https://h.example.com/a.png?w=1;sig=SECRET', 'https://h.example.com/a.png;s=SECRET', 'https://h.example.com/a.png#SECRET',
    'https://u:SECRET@h.example.com/a.png', 'https://SECRET@h.example.com/a.png', 'https://h.example.com?SECRET', `${GITHUB}/blob/main/a.png?token=SECRET`, `${GITHUB}/blob/main/a.png?raw=SECRET`]
  const items = imageRef(work, urls.flatMap(x => ['--after', x]))
  assert.equal(items.length, urls.length)
  items.forEach((x, i) => {
    assert.equal(x.STRIPPED, 'true', urls[i])
    assert.doesNotMatch(x.URL, /SECRET/i)
  })
})

test('imageRef_AddressThatCannotBeALink_IsInvalid', () => {
  const urls = ['ftp://example.com/a.png', 'file:///C:/a.png', 'javascript:/a.png', 'https://example.com/a b.png', 'https:///a.png', 'https://x.example/a"b', 'https://x.example/a<b', 'https://x.example/a\\b', 'https://x.example/a`b', 'https://u:p/w@x.example/a.png']
  assert.deepEqual(imageRef(work, urls.flatMap(x => ['--after', x])), urls.map(() => invalid))
})

/** Each image as "<path>: <what its copy holds>", sorted. @param {string} folder */
function branchImages(folder) {
  const { status, stdout, stderr } = runScript('branch-images.mjs', folder, ['--base', BASE])
  assert.equal(status, 0, stderr)
  return stdout.split('\n').filter(x => x !== '').map(x => {
    const [, path, copy] = /^BRANCH_IMAGE=(.*)\|(.*)$/.exec(x) ?? []
    return `${path}: ${readFileSync(copy, 'utf8')}`
  }).sort()
}

test('branchImages_BadArgumentsOrBase_Fails', () => {
  assert.equal(runScript('branch-images.mjs', work, []).status, USAGE)
  assert.equal(runScript('branch-images.mjs', work, ['--base', BASE, 'more']).status, USAGE)
  assert.equal(runScript('branch-images.mjs', work, ['--base', 'refs/heads/nope']).status, FAILED)
})

test('branchImages_NoImages_PrintsNothing', () => {
  const folder = repository('plain', { 'base.png': 'base' })
  commit(folder, 'code', { 'a.txt': 'code', 'folder.png/a.txt': 'a folder with an image name' })
  assert.deepEqual(branchImages(folder), [])
})

test('branchImages_EveryVersionInTheCommits_IsListed', () => {
  const folder = repository('history', { 'base.png': 'base' })
  commit(folder, 'add', { 'my shot é.png': 'secret' })
  commit(folder, 'redact', { 'my shot é.png': 'redacted' })
  commit(folder, 'folder', { 'd/Gone.PNG': 'deleted' })
  git(folder, 'rm', '-q', '-r', 'd')
  git(folder, 'mv', 'base.png', 'moved.png')
  commit(folder, 'remove and rename', { 'lfs.png': 'image', 'spec.pdf': 'document' })
  // An image from a merged branch, and one that exists only in the merge commit.
  git(folder, 'checkout', '-q', '-b', 'side', 'HEAD~1')
  commit(folder, 'side', { 'side.png': 'side' })
  git(folder, 'checkout', '-q', 'feature')
  git(folder, 'merge', '-q', '--no-commit', '--no-ff', 'side')
  commit(folder, 'merge', { 'merge.png': 'merge' })
  // What the base got meanwhile is not the branch's, also after a merge.
  git(folder, 'checkout', '-q', 'main')
  commit(folder, 'theirs', { 'theirs.png': 'theirs' })
  git(folder, 'update-ref', BASE, 'HEAD')
  git(folder, 'checkout', '-q', 'feature')
  git(folder, 'merge', '-q', '--no-edit', 'main')
  write(folder, { 'loose.png': 'uncommitted' })
  assert.deepEqual(branchImages(folder), ['d/Gone.PNG: deleted', 'lfs.png: image', 'merge.png: merge', 'my shot é.png: redacted', 'my shot é.png: secret', 'side.png: side', 'spec.pdf: document'])
})
