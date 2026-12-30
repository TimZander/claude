// Releases the sdd plugin, and checks that a pull request changes its version only as a release.
//
//   node scripts/sdd-release.mjs prepare [<x.y.z>]   # default: the next patch version
//   node scripts/sdd-release.mjs check <base>        # <base>: the commit to compare HEAD with
//
// A pull request that changes the plugin adds a note, plugins/sdd/unreleased/<name>.md, and leaves
// the version alone, so parallel pull requests never compete for a number. `prepare` sets the
// version, moves every note into a new "Upgrading to" section of the plugin's README, and lists the
// commits since the last release, to compare with the notes. It commits nothing.
// `check` fails when the version changed and the pull request isn't exactly such a release.
// Exit: 0 when done or allowed, 1 when refused, 2 for bad usage.
import { execFileSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'

const PLUGIN = 'plugins/sdd'
const MANIFEST = `${PLUGIN}/.claude-plugin/plugin.json`
const README = `${PLUGIN}/README.md`
const NOTES = `${PLUGIN}/unreleased`
const VERSION = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/
const VERSION_LINE = /("version"\s*:\s*")([^"]*)(")/
const HEADING = '## Upgrading to '

class Refused extends Error {}

/** @param {string[]} args */
const git = args => execFileSync('git', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })

/** @param {string} text */
function versionIn(text) {
  const version = JSON.parse(text).version
  if (!VERSION.test(version)) {
    throw new Refused(`${MANIFEST}: "${version}" isn't a version like 1.2.3`)
  }
  return version
}

/** Whether version a is newer than version b. @param {string} a @param {string} b */
function isNewer(a, b) {
  const [x, y] = [a, b].map(v => v.split('.').map(Number))
  const i = x.findIndex((n, at) => n !== y[at])
  return i !== -1 && x[i] > y[i]
}

/** @param {string} root */
const noteFiles = root => existsSync(join(root, NOTES))
  ? readdirSync(join(root, NOTES)).filter(x => x.endsWith('.md')).sort()
  : []

/** @param {string} root @param {string | undefined} wanted */
function prepare(root, wanted) {
  const manifest = readFileSync(join(root, MANIFEST), 'utf8')
  const current = versionIn(manifest)
  const version = wanted ?? current.replace(/\d+$/, x => String(Number(x) + 1))
  if (!isNewer(version, current)) {
    throw new Refused(`${version} isn't newer than ${current}`)
  }
  const files = noteFiles(root)
  const notes = files.map(x => readFileSync(join(root, NOTES, x), 'utf8').replace(/\r\n/g, '\n').trim())
  if (files.length === 0) {
    throw new Refused(`nothing to release: ${NOTES}/ has no notes`)
  }
  const empty = files.filter((_, i) => notes[i] === '')
  if (empty.length > 0) {
    throw new Refused(`empty notes: ${empty.join(', ')}`)
  }
  const readme = readFileSync(join(root, README), 'utf8')
  const at = readme.indexOf(`\n${HEADING}`) + 1
  if (at === 0) {
    throw new Refused(`${README} has no "${HEADING.trim()}" section to put the new one before`)
  }
  const section = `${HEADING}${version}\n\n`
    + 'Update the plugin (`/plugin update sdd`), then re-run `/sdd:init` on a branch and merge its PR.\n'
    + `What changes:\n\n${notes.join('\n')}\n\n`
  const eol = readme.includes('\r\n') ? '\r\n' : '\n'
  writeFileSync(join(root, README), readme.slice(0, at) + section.replace(/\n/g, eol) + readme.slice(at))
  writeFileSync(join(root, MANIFEST), manifest.replace(VERSION_LINE, `$1${version}$3`))
  files.forEach(x => rmSync(join(root, NOTES, x)))

  console.log(`sdd ${current} -> ${version}, with ${files.length} note(s): ${files.join(', ')}`)
  const last = git(['log', '-1', '--format=%H', '-G', '"version":', '--', MANIFEST]).trim()
  const commits = last === '' ? '' : git(['log', '--format=- %s', `${last}..HEAD`, '--', PLUGIN]).trim()
  console.log(`\nCommits to ${PLUGIN} since ${current}. Each one that people would notice needs a line in the README:\n${commits || '- none'}`)
  console.log(`\nNow edit the new section in ${README}, commit it all, and open the pull request.`)
}

/** @param {string} root @param {string} base */
function check(root, base) {
  const before = versionIn(git(['show', `${base}:${MANIFEST}`]))
  const after = versionIn(git(['show', `HEAD:${MANIFEST}`]))
  if (before === after) {
    console.log(`sdd stays at ${after}`)
    return
  }
  const problems = []
  if (!isNewer(after, before)) {
    problems.push(`${after} isn't newer than ${before}`)
  }
  const changed = git(['diff', '--name-only', '--no-renames', '-z', base, 'HEAD']).split('\0').filter(x => x !== '')
  const others = changed.filter(x => x !== MANIFEST && x !== README && !x.startsWith(`${NOTES}/`))
  if (others.length > 0) {
    problems.push(`a release changes only the version, the README and the notes, but this also changes: ${others.join(', ')}`)
  }
  const left = git(['ls-tree', '-r', '--name-only', '-z', 'HEAD', '--', `${NOTES}/`]).split('\0').filter(x => x.endsWith('.md'))
  if (left.length > 0) {
    problems.push(`notes that aren't in the release: ${left.join(', ')}`)
  }
  if (!git(['show', `HEAD:${README}`]).split(/\r?\n/).includes(`${HEADING}${after}`)) {
    problems.push(`${README} has no "${HEADING}${after}" section`)
  }
  if (problems.length > 0) {
    throw new Refused(`this changes sdd's version from ${before} to ${after}, but isn't a release:\n${problems.map(x => `- ${x}`).join('\n')}\n`
      + `Leave the version alone and describe the change in ${NOTES}/<name>.md. A release is its own pull request, made with \`node scripts/sdd-release.mjs prepare\`.`)
  }
  console.log(`sdd ${before} -> ${after} is a release`)
}

const [command, value, ...more] = process.argv.slice(2)
const isPrepare = command === 'prepare' && (value === undefined || VERSION.test(value))
const isCheck = command === 'check' && value !== undefined && value !== '' && !value.startsWith('-')
if (more.length > 0 || (!isPrepare && !isCheck)) {
  console.error('usage: node scripts/sdd-release.mjs prepare [<x.y.z>] | check <base>')
  process.exit(2)
}
try {
  const root = git(['rev-parse', '--show-toplevel']).trim()
  process.chdir(root)
  if (isPrepare) {
    prepare(root, value)
  } else {
    check(root, value)
  }
} catch (error) {
  console.error(`sdd-release: ${error instanceof Error ? error.message : error}`)
  process.exit(1)
}
