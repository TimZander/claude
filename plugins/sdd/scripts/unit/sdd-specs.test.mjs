// sdd-specs.mjs's pure helpers, and main()'s command-line checks outside a git checkout. Pins,
// the gate and the main-spec diff need git and the OpenSpec parsers: test_sdd.sh covers those.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { dirname, join } from 'node:path'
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

/** The git variables that would let git find a repository from a directory outside one. */
const GIT_LOCATORS = ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_CEILING_DIRECTORIES']

/**
 * Runs main() from a fresh temp directory that git can't place in any checkout, even when the
 * temp folder sits inside one or the tests run from a git hook: GIT_DIR and GIT_WORK_TREE are
 * unset and git may not look above the directory. Checks that before calling main(), so a test
 * can't pass because the directory turned out to be in a repository.
 *
 * Changes the process's current directory and environment, and puts both back before it returns.
 * That is safe because node --test runs each test file in its own process and the tests of one
 * file one after another.
 * @param {import('node:test').TestContext} t
 * @param {string[] | ((dir: string) => string[])} argv the arguments, or a function of the directory
 * @returns {Promise<{ code: number, out: string[], errors: string[], dir: string }>}
 */
async function mainOutsideGit(t, argv) {
  const dir = tempDir(t)
  const saved = GIT_LOCATORS.map(x => [x, process.env[x]])
  delete process.env.GIT_DIR
  delete process.env.GIT_WORK_TREE
  process.env.GIT_CEILING_DIRECTORIES = dirname(dir)
  const before = process.cwd()
  try {
    assert.throws(() => execFileSync('git', ['rev-parse', '--show-toplevel'], { cwd: dir, stdio: 'ignore' }), 'the temp directory is inside a git checkout')
    const out = t.mock.method(console, 'log', () => {})
    const errors = t.mock.method(console, 'error', () => {})
    process.chdir(dir)
    const code = await main(typeof argv === 'function' ? argv(dir) : argv)
    const lines = (/** @type {typeof out} */ m) => m.mock.calls.map(x => String(x.arguments[0]))
    return { code, out: lines(out), errors: lines(errors), dir }
  } finally {
    process.chdir(before)
    for (const [name, value] of saved) {
      if (value === undefined) {
        delete process.env[name]
      } else {
        process.env[name] = value
      }
    }
  }
}

// Each is a bad command line for one reason. All of them exit 2 with the usage text and no verdict
// line, without looking for the repository.
const BAD_COMMAND_LINES = [
  ['noCommand', []],
  ['unknownCommand', ['bogus']],
  ['inheritedPropertyName', ['toString']],
  ['pinWithoutChange', ['pin']],
  ['pinWithTwoChanges', ['pin', 'a', 'b']],
  ['checkWithoutRev', ['check']],
  ['checkWithEmptyRev', ['check', '--rev', '']],
  ['checkWithExtraArgument', ['check', '--rev', 'HEAD', 'extra']],
  ['checkWithUnknownOption', ['check', '--rev', 'HEAD', '--bogus']],
  ['gateWithoutDir', ['gate', '--change', 'add-x']],
  ['gateWithoutChange', ['gate', '--dir', '.']],
  ['requirementsWithoutBase', ['requirements', '--result', 'HEAD']],
  ['requirementsWithoutResult', ['requirements', '--base', 'HEAD']],
  ['specDiffWithoutOut', ['spec-diff', '--base', 'HEAD', '--result', 'HEAD']],
  ['specDiffWithoutBase', ['spec-diff', '--result', 'HEAD', '--out', 'diff.md']],
]

for (const [name, argv] of BAD_COMMAND_LINES) {
  test(`main_${name}OutsideGit_exitsWithUsage`, async t => {
    // Arrange
    const USAGE_EXIT = 2

    // Act
    const got = await mainOutsideGit(t, /** @type {string[]} */ (argv))

    // Assert
    assert.equal(got.code, USAGE_EXIT)
    assert.match(got.errors.join(' '), /^usage: sdd-specs\.mjs pin/)
    assert.deepEqual(got.out, [])
  })
}

test('main_validPinOutsideGit_exitsInternalError', async t => {
  // Arrange
  const INTERNAL_EXIT = 3

  // Act
  const got = await mainOutsideGit(t, ['pin', 'some-change'])

  // Assert
  assert.equal(got.code, INTERNAL_EXIT)
  assert.deepEqual(got.errors, ['sdd-specs: . is not a git repository'])
})

test('main_validCheckWithNonRepoDir_failsItsVerdict', async t => {
  // Arrange
  const INTERNAL_EXIT = 3

  // Act
  const got = await mainOutsideGit(t, dir => ['check', '-C', dir, '--rev', 'HEAD'])

  // Assert
  assert.equal(got.code, INTERNAL_EXIT)
  assert.deepEqual(got.errors, [`sdd-specs: ${got.dir} is not a git repository`])
  assert.equal(got.out.at(-1), 'base-pins: failure')
})
