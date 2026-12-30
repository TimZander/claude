// Every image that pushing HEAD would publish and the base does not already have. Used by
// craft-pr.md and create-pr.mjs, so that nobody pushes a screenshot with a secret in it unseen.
//
//   node branch-images.mjs --base <ref>
//
// It lists what the branch's commits contain, not what the files look like now: each version of an
// image is there, also one that a later commit replaced or deleted, or that came in with a merge.
//
// Prints one line per image, and nothing when there are none:
//   BRANCH_IMAGE=<path in the repository>|<copy to look at>
// The copy is empty when the image could not be written out. The copies stay in a new temporary
// folder; nothing deletes them.
//
// Exit: 0 on success, 1 when git fails, 2 on a usage error.
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { extname, join } from 'node:path'
import { UsageError, contents, git, run, shown } from './git.mjs'

const IMAGE = /\.(png|jpe?g|gif|webp|svg|bmp|tiff?|heic|avif|pdf)$/i

run('branch-images', () => {
  const [flag, base, ...rest] = process.argv.slice(2)
  if (flag !== '--base' || !base || rest.length > 0) {
    throw new UsageError('usage: node branch-images.mjs --base <ref>')
  }
  const cwd = process.cwd()
  // "<id> <path>" for every file and folder the base does not have, "<id>" for a commit.
  const found = git(cwd, ['rev-list', '--objects', 'HEAD', '--not', base, '--']).toString().split('\n')
    .map(x => ({ id: x.split(' ', 1)[0], path: x.slice(x.indexOf(' ') + 1) }))
    .filter(x => IMAGE.test(x.path))
  if (found.length === 0) {
    return
  }
  const types = git(cwd, ['cat-file', '--batch-check=%(objecttype)'], { input: found.map(x => `${x.id}\n`).join('') }).toString().split('\n')
  const images = found.filter((_, i) => types[i] !== 'tree')
  const folder = mkdtempSync(join(tmpdir(), 'craft-pr-branch-'))
  images.forEach(({ id, path }, i) => {
    let copy = join(folder, `${i + 1}${extname(path)}`)
    try {
      writeFileSync(copy, contents(cwd, id, path))
    } catch (error) {
      console.error(`branch-images: ${error instanceof Error ? error.message : error}`)
      copy = ''
    }
    console.log(`BRANCH_IMAGE=${shown(path)}|${shown(copy)}`)
  })
})
