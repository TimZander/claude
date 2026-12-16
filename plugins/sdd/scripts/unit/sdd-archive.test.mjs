// Unit tests for template/scripts/sdd/sdd-archive.mjs: its usage errors, the retried rename, and
// the text rules that keep output from a PR from passing for a verdict. What it does to a
// repository is covered by the smoke test's areas archive, verify, installed, pins and settings.
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { captured, SCRIPTS, tempDir } from './helpers.mjs'

const { cleanEnv, gateProblems, linesOf, neutralise, rename, run, shown } = await import(pathToFileURL(join(SCRIPTS, 'sdd-archive.mjs')).href)

/** Text as sdd-archive.mjs handles it: one character per byte. @param {string} s */
const bytes = s => Buffer.from(s, 'utf8').toString('latin1')

/**
 * A rename that fails with a code a number of times, then works.
 * @param {string} code
 * @param {number} failures
 */
function failing(code, failures) {
  const calls = { attempts: 0, waits: 0 }
  return {
    calls,
    attempt: () => {
      calls.attempts++
      if (calls.attempts <= failures) {
        throw Object.assign(new Error(code), { code })
      }
    },
    wait: () => { calls.waits++ },
  }
}

test('cleanEnv_NamesThatPointGitElsewhere_AreLeftOut', t => {
  // Arrange
  const onWindows = process.platform === 'win32'
  const unwanted = ['GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GITHUB_TOKEN', 'GH_TOKEN']
  const before = { ...process.env }
  t.after(() => {
    Object.keys(process.env).filter(x => !(x in before)).forEach(x => { delete process.env[x] })
    Object.assign(process.env, before)
  })
  // Windows keeps the case a name was first set with, and git finds it in any case.
  for (const name of unwanted) {
    delete process.env[name]
    process.env[onWindows ? name.toLowerCase() : name] = 'elsewhere'
  }
  process.env.SDD_TEST_KEPT = 'kept'

  // Act
  const env = cleanEnv()

  // Assert
  assert.deepEqual(Object.keys(env).filter(x => unwanted.includes(x.toUpperCase())), [])
  assert.equal(env.SDD_TEST_KEPT, 'kept')
  assert.equal(env.GIT_NO_REPLACE_OBJECTS, '1')
})

test('run_BadCommandLine_PrintsUsageAndNoVerdict', async () => {
  // Arrange
  const usageError = 2
  const commandLines = [
    [], ['--help'], ['bogus'], ['active', 'extra'], ['run', '-C'], ['active', '-C', ''], ['verify'], ['verify', '--base', 'HEAD'],
    ['verify', '--base', 'HEAD', '--result'], ['verify', '--base', '', '--result', 'HEAD'],
    ['verify', '--base', 'a', '--result', 'b', '--other', 'c'],
  ]
  for (const argv of commandLines) {
    const { io, out, err } = captured()

    // Act
    const status = await run(argv, io)

    // Assert
    assert.equal(status, usageError, argv.join(' '))
    assert.deepEqual(out, [], argv.join(' '))
    assert.match(err[0], /^usage: /)
  }
})

test('run_VerifyOutsideARepository_EndsWithAFailureVerdict', async t => {
  // Arrange
  const internalError = 3
  const dir = join(tempDir(t), 'missing')
  const { io, out } = captured()

  // Act
  const status = await run(['verify', '-C', dir, '--base', 'a', '--result', 'b'], io)

  // Assert
  assert.equal(status, internalError)
  assert.match(out[0], /^- reason: .* is not a git repository$/)
  assert.equal(out.at(-1), 'archive-mechanical: failure')
})

test('run_ActiveOutsideARepository_PrintsNoVerdict', async t => {
  // Arrange
  const internalError = 3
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
  assert.equal(status, internalError)
  assert.deepEqual(out, [])
})

test('rename_BusyOnWindows_IsTriedAgain', () => {
  // Arrange
  const failures = 2
  const { calls, attempt, wait } = failing('EBUSY', failures)

  // Act
  rename('a', 'b', { attempt, wait, platform: 'win32' })

  // Assert
  assert.deepEqual(calls, { attempts: failures + 1, waits: failures })
})

test('rename_StaysBusyOnWindows_GivesUpWithTheError', () => {
  // Arrange
  const tries = 10
  const { calls, attempt, wait } = failing('EPERM', Infinity)

  // Act
  const act = () => rename('a', 'b', { attempt, wait, platform: 'win32' })

  // Assert
  assert.throws(act, { code: 'EPERM' })
  assert.equal(calls.attempts, tries)
})

test('rename_OtherErrorOrPlatform_IsNotTriedAgain', () => {
  // Arrange
  const cases = [{ code: 'ENOENT', platform: 'win32' }, { code: 'EPERM', platform: 'linux' }]
  for (const { code, platform } of cases) {
    const { calls, attempt, wait } = failing(code, Infinity)

    // Act
    const act = () => rename('a', 'b', { attempt, wait, platform })

    // Assert
    assert.throws(act, { code })
    assert.deepEqual(calls, { attempts: 1, waits: 0 }, `${code} on ${platform}`)
  }
})

test('neutralise_WorkflowCommands_AreBroken', () => {
  // Arrange
  const line = 'a ##[error]b ##vso[x]c ##VsO[y]d ::set e'

  // Act
  const result = neutralise(line)

  // Assert
  assert.equal(result, 'a #\\u0023[error]b #\\u0023vso[x]c #\\u0023VsO[y]d :\\u003aset e')
})

test('neutralise_CarriageReturn_StartsNoLine', () => {
  // Arrange
  const line = '  | a\rarchive-mechanical: success'

  // Act
  const result = neutralise(line)

  // Assert
  assert.equal(result, '  | a archive-mechanical: success')
})

test('neutralise_OrdinaryText_IsUnchanged', () => {
  // Arrange
  const line = '- changed outside openspec/: src/a:b#[c].md'

  // Act
  const result = neutralise(line)

  // Assert
  assert.equal(result, line)
})

test('shown_PrintableAscii_IsUnchanged', () => {
  // Arrange
  const name = "docs/a b's [1].md"

  // Act
  const result = shown(name)

  // Assert
  assert.equal(result, name)
})

test('shown_UnusualCharacters_AreQuotedOnOneLine', () => {
  // Arrange
  const names = new Map([
    ['a\nb', '"a\\nb"'], ['a"b', '"a\\"b"'], ['é', '"é"'], ['a b', '"a\\u{2028}b"'], ['a‮b', '"a\\u{202e}b"'], ['a\u007fb', '"a\\u{7f}b"'],
  ])
  for (const [name, expected] of names) {
    // Act
    const result = shown(bytes(name))

    // Assert
    assert.equal(result, bytes(expected))
  }
})

test('linesOf_TrailingBreaksAndNuls_AreDropped', () => {
  // Arrange
  const output = 'a\0b\n\nc\n\n\n'

  // Act
  const lines = linesOf(output)
  const none = linesOf('\n\n')

  // Assert
  assert.deepEqual(lines, ['ab', '', 'c'])
  assert.deepEqual(none, [])
})

test('linesOf_WindowsLineBreaks_LeaveNoCarriageReturn', () => {
  // Arrange
  const output = 'a\r\nb\r\n\r\n'

  // Act
  const lines = linesOf(output)

  // Assert
  assert.deepEqual(lines, ['a', 'b'])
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
