// sdd-specs.mjs's pure helpers and its usage errors. Pins, the gate and the main-spec diff need
// git and the OpenSpec parsers: test_sdd.sh covers those.
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { SCRIPTS, tempDir } from './helpers.mjs'

const { clean, main } = await import(pathToFileURL(join(SCRIPTS, 'sdd-specs.mjs')).href)

test('clean_tab_becomesASpace', () => {
  // Arrange
  const text = 'a\tb'

  // Act
  const got = clean(text)

  // Assert
  assert.equal(got, 'a b')
})

test('clean_loggingCommands_breaksThem', () => {
  // Arrange
  const text = '##vso[task.complete] ##VsO[x] ##[group] ::error::'

  // Act
  const got = clean(text)

  // Assert
  const BACKSLASH = String.fromCharCode(92)
  const hash = `#${BACKSLASH}u0023`
  const colon = `:${BACKSLASH}u003a`
  assert.equal(got, `${hash}vso[task.complete] ${hash}VsO[x] ${hash}[group] ${colon}error${colon}`)
})

test('clean_plainText_isUnchanged', () => {
  // Arrange
  const text = 'a-menu: 1 unfinished task (1.2) in tasks.md # [x]: done'

  // Act
  const got = clean(text)

  // Assert
  assert.equal(got, text)
})

/**
 * Runs main() with a directory that isn't in a git checkout as the current directory.
 * @param {import('node:test').TestContext} t
 * @param {string[]} argv
 */
async function mainOutsideGit(t, argv) {
  const dir = tempDir(t)
  const errors = t.mock.method(console, 'error', () => {})
  const before = process.cwd()
  process.chdir(dir)
  try {
    return { code: await main(argv), errors: errors.mock.calls.map(x => String(x.arguments[0])) }
  } finally {
    process.chdir(before)
  }
}

test('main_unknownCommandOutsideGit_exitsWithUsage', async t => {
  // Arrange
  const USAGE_EXIT = 2

  // Act
  const got = await mainOutsideGit(t, ['bogus'])

  // Assert
  assert.equal(got.code, USAGE_EXIT)
  assert.match(got.errors.join(' '), /^usage: sdd-specs\.mjs pin/)
})

test('main_pinWithoutChangeOutsideGit_exitsWithUsage', async t => {
  // Arrange
  const USAGE_EXIT = 2

  // Act
  const got = await mainOutsideGit(t, ['pin'])

  // Assert
  assert.equal(got.code, USAGE_EXIT)
  assert.match(got.errors.join(' '), /^usage: sdd-specs\.mjs pin/)
})

test('main_validPinOutsideGit_exitsInternalError', async t => {
  // Arrange
  const INTERNAL_EXIT = 3

  // Act
  const got = await mainOutsideGit(t, ['pin', 'some-change'])

  // Assert
  assert.equal(got.code, INTERNAL_EXIT)
  assert.match(got.errors.join(' '), /is not a git repository/)
})
