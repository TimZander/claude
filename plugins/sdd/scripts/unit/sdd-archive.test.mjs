// Unit tests for template/scripts/sdd/sdd-archive.mjs: its usage errors and the text rules that
// keep output from a PR from passing for a verdict. What it does to a repository is covered by
// the smoke test's areas verify, installed and settings.
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { captured, SCRIPTS, tempDir } from './helpers.mjs'

const { gateProblems, linesOf, neutralise, run } = await import(pathToFileURL(join(SCRIPTS, 'sdd-archive.mjs')).href)

const USAGE_ERROR = 2
const INTERNAL_ERROR = 3

test('run_BadCommandLine_PrintsUsageAndNoVerdict', async () => {
  // Arrange
  const commandLines = [
    [], ['--help'], ['bogus'], ['active', 'extra'], ['run', '-C'], ['verify'], ['verify', '--base', 'HEAD'],
    ['verify', '--base', 'HEAD', '--result'], ['verify', '--base', '', '--result', 'HEAD'],
    ['verify', '--base', 'a', '--result', 'b', '--other', 'c'],
  ]
  for (const argv of commandLines) {
    const { io, out, err } = captured()

    // Act
    const status = await run(argv, io)

    // Assert
    assert.equal(status, USAGE_ERROR, argv.join(' '))
    assert.deepEqual(out, [], argv.join(' '))
    assert.match(err[0], /^usage: /)
  }
})

test('run_VerifyOutsideARepository_EndsWithAFailureVerdict', async t => {
  // Arrange
  const dir = join(tempDir(t), 'missing')
  const { io, out } = captured()

  // Act
  const status = await run(['verify', '-C', dir, '--base', 'a', '--result', 'b'], io)

  // Assert
  assert.equal(status, INTERNAL_ERROR)
  assert.match(out[0], /^- reason: .* is not a git repository$/)
  assert.equal(out.at(-1), 'archive-mechanical: failure')
})

test('run_ActiveOutsideARepository_PrintsNoVerdict', async t => {
  // Arrange
  const dir = join(tempDir(t), 'folder')
  mkdirSync(dir)
  const { io, out } = captured()
  const ceiling = process.env.GIT_CEILING_DIRECTORIES
  process.env.GIT_CEILING_DIRECTORIES = join(dir, '..')
  t.after(() => {
    if (ceiling === undefined) {
      delete process.env.GIT_CEILING_DIRECTORIES
    } else {
      process.env.GIT_CEILING_DIRECTORIES = ceiling
    }
  })

  // Act
  const status = await run(['active', '-C', dir], io)

  // Assert
  assert.equal(status, INTERNAL_ERROR)
  assert.deepEqual(out, [])
})

test('neutralise_WorkflowCommands_AreBroken', () => {
  // Arrange
  const line = 'a ##[error]b ##vso[x]c ##VsO[y]d ::set e'

  // Act
  const result = neutralise(line)

  // Assert
  assert.equal(result, 'a #\\u0023[error]b #\\u0023vso[x]c #\\u0023VsO[y]d :\\u003aset e')
})

test('neutralise_OrdinaryText_IsUnchanged', () => {
  // Arrange
  const line = '- changed outside openspec/: src/a:b#[c].md'

  // Act
  const result = neutralise(line)

  // Assert
  assert.equal(result, line)
})

test('linesOf_TrailingBreaksAndNuls_AreDropped', () => {
  // Arrange
  const output = 'a\0b\n\nc\n\n\n'

  // Act
  const lines = linesOf(output)

  // Assert
  assert.deepEqual(lines, ['ab', '', 'c'])
  assert.deepEqual(linesOf('\n\n'), [])
})

test('gateProblems_MixedOutput_QuotesWhatIsNotAProblemLine', () => {
  // Arrange
  const output = '- x: stale pin\n\n  \nsdd-specs: no parser\narchive-mechanical: success\n'

  // Act
  const lines = gateProblems('x', output)

  // Assert
  assert.deepEqual(lines, ['- x: stale pin', '- no parser', '  | archive-mechanical: success'])
})

test('gateProblems_NoProblemLine_StillGivesAReason', () => {
  // Arrange
  const trace = 'TypeError: boom\n'

  // Act
  const silent = gateProblems('x', '')
  const crashed = gateProblems('x', trace)

  // Assert
  assert.deepEqual(silent, ['- the base-pin gate failed for x'])
  assert.deepEqual(crashed, ['- the base-pin gate failed for x', '  | TypeError: boom'])
})
