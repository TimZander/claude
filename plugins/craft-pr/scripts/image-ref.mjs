// How images can appear in a pull request description. Used by craft-pr.md, so that the agent never
// edits a link or looks up an old version of an image itself.
//
//   node image-ref.mjs --base <ref> {--before|--after} <path-or-url>...
//
// <ref> is the PR's base as a fetched ref (e.g. refs/remotes/origin/main). Repeat --before and
// --after for each image; use --after for reference images. --before gives the file as it was where
// the branch started, when it existed there, so an image edited in place or deleted still shows its
// old content.
//
// Prints, for each image in the order given, ITEM=<number> and then:
//   IMAGE=file      FILE= is the image to look at and to attach
//   IMAGE=embed     URL= loads as an image on GitHub: write ![alt](URL)
//   IMAGE=link      URL= is any other address: write [name](URL)
//   IMAGE=missing   there is no such file
//   IMAGE=invalid   a URL that is not http(s), or that holds characters a link cannot
//   STRIPPED=true   with embed or link: the URL had a login, or something after `?`, `;` or `#`.
//                   Those can carry an access token, so they are always removed; the address may
//                   not open without them
//
// Old versions are written to a new temporary folder; nothing deletes it.
//
// Exit: 0 when every image was handled, 1 when git fails, 2 on a usage error.
import { mkdtempSync, realpathSync, statSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { basename, dirname, isAbsolute, join, relative, resolve } from 'node:path'
import { UsageError, contents, git, run, shown } from './git.mjs'

/** Two letters or more, so that C:/ is not a scheme. */
const URL_LIKE = /^[a-z][a-z0-9+.-]+:\//i
const GITHUB_FILE = /^\/[^/]+\/[^/]+\/blob\/.+\.(png|jpe?g|gif|webp|svg)$/i
const GITHUB_UPLOAD = /^\/user-attachments\/assets\/./i
const cwd = process.cwd()

/** @param {string} text */
function describeUrl(text) {
  // new URL() would repair these, and nobody can say into what.
  if (!/^https?:\/\/[^/]/i.test(text) || /[\s\x00-\x1f\x7f<>"`\\]/.test(text) || !URL.canParse(text)) {
    return ['IMAGE=invalid']
  }
  const url = new URL(text)
  const [path] = url.pathname.split(';')
  const isGitHub = url.host === 'github.com'
  const isFile = isGitHub && GITHUB_FILE.test(path)
  const stripped = url.username || url.password || url.hash || path !== url.pathname || (url.search && !(isFile && url.search === '?raw=true'))
  // Only GitHub's own image addresses are known to load in a description. The encoded characters
  // would end the Markdown link or the table cell early.
  const kept = `${url.protocol}//${url.host}${path}`.replace(/[()|]/g, x => `%${x.charCodeAt(0).toString(16).toUpperCase()}`)
  return [
    ...(stripped ? ['STRIPPED=true'] : []),
    `IMAGE=${isFile || (isGitHub && GITHUB_UPLOAD.test(path)) ? 'embed' : 'link'}`,
    `URL=${kept}${isFile ? '?raw=true' : ''}`,
  ]
}

/** @param {string} path */
const isFolder = path => statSync(path, { throwIfNoEntry: false })?.isDirectory() ?? false

/**
 * The absolute path, whether or not the file exists. Its folder is resolved through links, short
 * names and letter case as far as it exists, as git reports the repository's folder.
 * @param {string} given
 */
function absolute(given) {
  let path = given.replace(/^~(?=[\\/])/, () => homedir())
  if (process.platform === 'win32') {
    path = path.replace(/^\/([a-z])(?=\/)/i, '$1:')
  }
  path = resolve(cwd, path)
  let folder = dirname(path)
  while (!isFolder(folder) && dirname(folder) !== folder) {
    folder = dirname(folder)
  }
  return isFolder(folder) ? join(realpathSync.native(folder), relative(folder, path)) : path
}

/** What old versions need, looked up once and only when there is a Before image. @param {string} base */
function openRepository(base) {
  const root = realpathSync.native(git(cwd, ['rev-parse', '--show-toplevel']).toString().replace(/\r?\n$/, ''))
  const start = git(cwd, ['merge-base', base, 'HEAD']).toString().trim()
  const names = git(cwd, ['ls-tree', '-r', '-z', '--name-only', '--full-tree', start]).toString().split('\0')
  return { root, start, names, folder: mkdtempSync(join(tmpdir(), 'craft-pr-before-')) }
}

/** @param {string} name */
const folded = name => name.normalize('NFC').toLowerCase()

/** The file as it was where the branch started, written out, or undefined when it wasn't there. @param {ReturnType<typeof openRepository>} repository @param {string} path @param {number} number */
function oldVersion({ root, start, names, folder }, path, number) {
  const inside = relative(root, path)
  if (inside === '' || isAbsolute(inside) || /^\.\.([\\/]|$)/.test(inside)) {
    return undefined
  }
  const wanted = process.platform === 'win32' ? inside.replaceAll('\\', '/') : inside
  // git minds the case of a name even where the file system doesn't.
  const name = names.includes(wanted) ? wanted : names.find(x => folded(x) === folded(wanted))
  if (name === undefined) {
    return undefined
  }
  const copy = join(folder, `${number}-${basename(name)}`)
  writeFileSync(copy, contents(cwd, `${start}:${name}`, name))
  return copy
}

run('image-ref', () => {
  const usage = new UsageError('usage: node image-ref.mjs --base <ref> {--before|--after} <path-or-url>...')
  const args = process.argv.slice(2)
  let base = ''
  /** @type {{ before: boolean, given: string }[]} */
  const items = []
  for (let i = 0; i < args.length; i += 2) {
    const [flag, value] = [args[i], args[i + 1]]
    if (!value || !['--base', '--before', '--after'].includes(flag)) {
      throw usage
    }
    if (flag === '--base') {
      base = value
    } else {
      items.push({ before: flag === '--before', given: value })
    }
  }
  if (base === '' || items.length === 0) {
    throw usage
  }
  /** @type {ReturnType<typeof openRepository> | undefined} */
  let repository
  items.forEach(({ before, given }, i) => {
    console.log(`ITEM=${i + 1}`)
    if (URL_LIKE.test(given)) {
      console.log(describeUrl(given).join('\n'))
      return
    }
    let file = absolute(given)
    if (before) {
      repository ??= openRepository(base)
      file = oldVersion(repository, file, i + 1) ?? file
    }
    console.log(statSync(file, { throwIfNoEntry: false })?.isFile() ? `IMAGE=file\nFILE=${shown(file)}` : 'IMAGE=missing')
  })
})
