// Tests scripts/sdd-release.mjs against small git repositories: node scripts/test_sdd-release.mjs
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'

const SCRIPT = join(dirname(fileURLToPath(import.meta.url)), 'sdd-release.mjs')
const MANIFEST = 'plugins/sdd/.claude-plugin/plugin.json'
const README = 'plugins/sdd/README.md'
const NOTE = 'plugins/sdd/unreleased/b-note.md'
const CODE = 'plugins/sdd/template/x.mjs'

/** A repository at version 1.2.9, with one commit. */
function repo(t) {
  const dir = mkdtempSync(join(tmpdir(), 'sdd-release-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const git = (...args) => execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false',
    '-c', 'core.autocrlf=false', '-c', 'core.hooksPath=/dev/null', ...args], { cwd: dir, encoding: 'utf8', stdio: 'pipe' })
  const write = (path, text) => {
    mkdirSync(dirname(join(dir, path)), { recursive: true })
    writeFileSync(join(dir, path), text)
  }
  const r = {
    write,
    read: path => readFileSync(join(dir, path), 'utf8'),
    has: path => existsSync(join(dir, path)),
    commit: message => { git('add', '-A'); git('commit', '-q', '-m', message) },
    run: (...args) => {
      const { status, stdout, stderr } = spawnSync(process.execPath, [SCRIPT, ...args], { cwd: dir, encoding: 'utf8' })
      return { status, out: stdout + stderr }
    },
  }
  git('init', '-q')
  write(MANIFEST, '{\n  "name": "sdd",\n  "version": "1.2.9",\n  "description": "d"\n}\n')
  write(README, '# sdd\n\n## Install\n\nx\n\n## Upgrading to 1.2.9\n\nold\n')
  write(CODE, '1\n')
  r.commit('sdd 1.2.9')
  return r
}

test('prepare_TwoNotes_ReleasesTheNextPatchWithBoth', t => {
  // Arrange
  const r = repo(t)
  r.write(NOTE, '- **B.** second\n')
  r.write('plugins/sdd/unreleased/a-note.md', '- **A.** first\r\n')
  r.write(CODE, '2\n')
  r.commit('a change people notice')

  // Act
  const { status, out } = r.run('prepare')

  // Assert
  assert.equal(status, 0, out)
  assert.equal(r.read(MANIFEST), '{\n  "name": "sdd",\n  "version": "1.2.10",\n  "description": "d"\n}\n')
  assert.match(r.read(README), /x\n\n## Upgrading to 1\.2\.10\n\n[^#]*- \*\*A\.\*\* first\n- \*\*B\.\*\* second\n\n## Upgrading to 1\.2\.9\n\nold\n$/)
  assert.equal(r.has(NOTE), false)
  assert.match(out, /- a change people notice/)
  assert.doesNotMatch(out, /- sdd 1\.2\.9/)
})

test('prepare_AReadmeWithWindowsLineEndings_KeepsThem', t => {
  // Arrange
  const r = repo(t)
  r.write(README, r.read(README).replace(/\n/g, '\r\n'))
  r.write(NOTE, '- x\n')

  // Act
  const { status, out } = r.run('prepare', '2.0.0')

  // Assert
  assert.equal(status, 0, out)
  assert.match(r.read(README), /## Upgrading to 2\.0\.0\r\n/)
  assert.doesNotMatch(r.read(README), /[^\r]\n/)
})

test('prepare_NothingToRelease_ChangesNothing', t => {
  // Arrange
  const r = repo(t)
  const manifest = r.read(MANIFEST)

  // Act
  const none = r.run('prepare')
  r.write(NOTE, ' \n')
  const empty = r.run('prepare')
  r.write(NOTE, '- x\n')
  const older = r.run('prepare', '1.2.9')

  // Assert
  assert.deepEqual([none.status, empty.status, older.status], [1, 1, 1])
  assert.match(none.out, /no notes/)
  assert.match(empty.out, /empty notes: b-note\.md/)
  assert.match(older.out, /isn't newer/)
  assert.equal(r.read(MANIFEST), manifest)
  assert.equal(r.has(NOTE), true)
})

test('check_AChangeWithANote_IsAllowed', t => {
  // Arrange
  const r = repo(t)
  r.write(CODE, '2\n')
  r.write(NOTE, '- x\n')
  r.commit('change')

  // Act
  const { status, out } = r.run('check', 'HEAD^1')

  // Assert
  assert.equal(status, 0, out)
})

test('check_WhatPrepareMade_IsARelease', t => {
  // Arrange
  const r = repo(t)
  r.write(NOTE, '- x\n')
  r.commit('change')
  r.run('prepare')
  r.commit('release')

  // Act
  const { status, out } = r.run('check', 'HEAD^1')

  // Assert
  assert.equal(status, 0, out)
  assert.match(out, /1\.2\.9 -> 1\.2\.10 is a release/)
})

for (const [what, change, message] of [
  ['CodeChangesToo', r => r.write(CODE, '2\n'), /also changes: plugins\/sdd\/template\/x\.mjs/],
  ['ANoteIsLeft', r => r.write(NOTE, '- x\n'), /aren't in the release: plugins\/sdd\/unreleased\/b-note\.md/],
  ['NoUpgradeSection', r => r.write(README, '# sdd\n\n## Upgrading to 1.2.100\n'), /no "## Upgrading to 1\.2\.10" section/],
  ['AnOlderVersion', r => r.write(MANIFEST, '{ "version": "1.2.8" }\n'), /1\.2\.8 isn't newer than 1\.2\.9/],
]) {
  test(`check_AVersionChangeWhere${what}_IsRefused`, t => {
    // Arrange
    const r = repo(t)
    r.write(MANIFEST, '{ "version": "1.2.10" }\n')
    r.write(README, '# sdd\n\n## Upgrading to 1.2.10\n\nnew\n')
    change(r)
    r.commit('change')

    // Act
    const { status, out } = r.run('check', 'HEAD^1')

    // Assert
    assert.equal(status, 1, out)
    assert.match(out, message)
  })
}

test('run_BadArguments_ExitsUsage', t => {
  // Arrange
  const r = repo(t)
  const bad = [[], ['bogus'], ['prepare', 'v1.3.0'], ['prepare', '1.3'], ['prepare', '1.3.0', 'x'], ['check'], ['check', '--all']]

  for (const args of bad) {
    // Act
    const { status } = r.run(...args)

    // Assert
    assert.equal(status, 2, args.join(' '))
  }
})
