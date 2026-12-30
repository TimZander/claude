// Unit tests for template/scripts/sdd/sdd-archive.mjs: its usage errors, the retried rename, and
// the text rules that keep output from a PR from passing for a verdict. What it does to a
// repository is covered by the smoke test's areas archive, verify, installed, pins and settings.
import assert from 'node:assert/strict'
import { mkdirSync, readdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { captured, SCRIPTS, tempDir } from './helpers.mjs'

const { cleanEnv, gateProblems, gitFromPathOnly, idIn, linesOf, neutralise, openspecEnv, rename, run, shown, withoutFilters } = await import(pathToFileURL(join(SCRIPTS, 'sdd-archive.mjs')).href)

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

test('gitFromPathOnly_WindowsNodeThatIgnoresTheSetting_Throws', () => {
  // Arrange: Node 20's libuv, the last without the setting, two that compare wrongly as text or by
  // minor alone, and versions that can't be read, which count as too old
  const tooOld = ['1.46.0', '1.47.0', '1.9.1', '0.100.0', 'v1.48.0', '1.48', 'abc', '', undefined]
  for (const uv of tooOld) {
    /** @type {Record<string, string | undefined>} */
    const env = {}
    // Act and assert
    assert.throws(() => gitFromPathOnly({ platform: 'win32', node: 'v20.20.2', uv, env }), /Node\.js v20\.20\.2 on Windows .* use Node\.js \^22\.13\.0 \|\| >=23\.5\.0$/, String(uv))
    assert.deepEqual(env, {}, String(uv))
  }
})

test('gitFromPathOnly_WindowsNodeThatHonoursTheSetting_SetsIt', () => {
  // Arrange
  const newEnough = ['1.48.0', '1.49.2', '1.100.0', '2.0.0']
  for (const uv of newEnough) {
    /** @type {Record<string, string | undefined>} */
    const env = {}
    // Act
    gitFromPathOnly({ platform: 'win32', node: 'v22.13.0', uv, env })
    // Assert
    assert.deepEqual(env, { NoDefaultCurrentDirectoryInExePath: '1' }, uv)
  }
})

test('gitFromPathOnly_OtherPlatformsWithAnOldNode_DoesNothing', () => {
  for (const platform of ['linux', 'darwin']) {
    // Arrange
    /** @type {Record<string, string | undefined>} */
    const env = {}
    // Act
    gitFromPathOnly({ platform, node: 'v20.20.2', uv: '1.46.0', env })
    // Assert
    assert.deepEqual(env, {}, platform)
  }
})

// Only that a new script isn't forgotten: the smoke test's area old-node runs each of these.
test('gitFromPathOnly_EveryScriptThatStartsGit_CallsIt', () => {
  // Arrange
  const expected = ['check-specs.mjs', 'sdd-archive.mjs', 'sdd-azure-pr.mjs', 'sdd-azure.mjs', 'sdd-specs.mjs']
  const sources = readdirSync(SCRIPTS).filter(x => x.endsWith('.mjs')).map(x => ({ name: x, code: readFileSync(join(SCRIPTS, x), 'utf8') }))
  // Act
  const starters = sources.filter(x => /\(\s*(['"`])git(\.exe)?\1\s*[,)]|=\s*(['"`])git(\.exe)?\3|\bexec(Sync)?\(\s*['"`]git\b/.test(x.code))
  // Assert
  assert.deepEqual(starters.map(x => x.name).sort(), expected)
  assert.deepEqual(starters.filter(x => !/^ +gitFromPathOnly\(\)$/m.test(x.code)).map(x => x.name), [])
})

test('cleanEnv_NamesThatPointGitElsewhere_AreLeftOut', t => {
  // Arrange
  const onWindows = process.platform === 'win32'
  const unwanted = ['GIT_CONFIG', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GITHUB_TOKEN', 'GH_TOKEN', 'SDD_ARCHIVE_EXIT_BASE']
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
  assert.equal(env.GIT_LFS_SKIP_SMUDGE, '1')
})

/** Sets each name to a dummy value, until the test ends. @param {{ after: (fn: () => void) => void }} t @param {string[]} names */
function planted(t, names) {
  const before = { ...process.env }
  t.after(() => {
    names.filter(x => !(x in before)).forEach(x => { delete process.env[x] })
    Object.assign(process.env, before)
  })
  names.forEach(x => { process.env[x] = 'dummy' })
}

test('cleanEnv_NamesGitMayNeed_AreKept', t => {
  // Arrange
  const names = ['AZURE_DEVOPS_EXT_PAT', 'GIT_SSL_KEY', 'GCM_CREDENTIAL_STORE', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0']
  planted(t, names)

  // Act
  const env = cleanEnv()

  // Assert
  assert.deepEqual(names.filter(x => !(x in env)), [])
})

test('openspecEnv_AnyOtherName_IsLeftOut', t => {
  // Arrange
  const names = [
    'GITHUB_TOKEN', 'GH_TOKEN', 'AZURE_DEVOPS_EXT_PAT', 'SYSTEM_ACCESSTOKEN', 'DB_PASS', 'MYSQL_PWD', 'npm_config__auth', 'STORAGE_KEY1',
    'AZURE_STORAGE_SAS', 'HTTPS_PROXY', 'GIT_CONFIG_VALUE_0', 'GIT_DIR', 'NODE_AUTH_TOKEN', 'A_NAME_NOBODY_KNOWS',
  ]
  planted(t, names)

  // Act
  const got = Object.keys(openspecEnv()).map(x => x.toUpperCase())

  // Assert
  assert.deepEqual(names.filter(x => got.includes(x.toUpperCase())), [])
})

test('openspecEnv_NamesOpenSpecAndNodeRead_AreKeptWithTelemetryOff', t => {
  // Arrange
  const names = ['HOME', 'LC_ALL', 'XDG_CONFIG_HOME', 'NO_COLOR', 'NODE_OPTIONS', 'OPENSPEC_CONCURRENCY', 'EDITOR', 'APPDATA', 'SystemRoot', 'NoDefaultCurrentDirectoryInExePath']
  planted(t, [...names, 'OPENSPEC_TELEMETRY'])

  // Act
  const env = openspecEnv()

  // Assert
  const got = Object.keys(env).map(x => x.toUpperCase())
  assert.deepEqual([...names, 'PATH'].filter(x => !got.includes(x.toUpperCase())), [])
  assert.equal(env.OPENSPEC_TELEMETRY, '0')
})

test('idIn_OneIdAndNothingElse_IsRead', () => {
  // Arrange
  const SHA1_LENGTH = 40
  const SHA256_LENGTH = 64
  const ids = [SHA1_LENGTH, SHA256_LENGTH].map(x => 'a'.repeat(x))

  // Act
  const read = ids.map(x => idIn(`${x}\n`))

  // Assert
  assert.deepEqual(read, ids)
})

test('idIn_AnythingElseWithTheId_IsNoId', () => {
  // Arrange
  const SHA1_LENGTH = 40
  const id = 'a'.repeat(SHA1_LENGTH)
  const outputs = ['', '\n', `warning: x\n${id}\n`, `${id}\n${id}\n`, `${id}\nx`, ` ${id}\n`, `${id}a\n`, id.slice(1)]

  // Act
  const read = outputs.map(x => idIn(x))

  // Assert
  assert.deepEqual(read, outputs.map(() => ''))
})

test('withoutFilters_DottedName_TurnsOffEveryCommandOfIt', () => {
  // Arrange
  const settings = 'filter.a.b.clean\0filter.a.b.required\0'

  // Act
  const args = withoutFilters(settings)

  // Assert
  assert.deepEqual(args, ['-c', 'filter.a.b.clean=', '-c', 'filter.a.b.smudge=', '-c', 'filter.a.b.process=', '-c', 'filter.a.b.required=false'])
})

test('withoutFilters_NoFilters_AddsNothing', () => {
  // Arrange
  const settings = ''

  // Act
  const args = withoutFilters(settings)

  // Assert
  assert.deepEqual(args, [])
})

test('withoutFilters_NameOutsideAscii_IsPassedAsText', () => {
  // Arrange
  const settings = bytes('filter.caf\u00e9.clean\0')

  // Act
  const [, first] = withoutFilters(settings)

  // Assert
  assert.equal(first, 'filter.caf\u00e9.clean=')
})

test('withoutFilters_NameGitCannotBeGiven_Throws', () => {
  // Arrange
  const names = ['a=b', 'caf\u00e9']

  // Act
  const acts = names.map(x => () => withoutFilters(`filter.${x}.clean\0`))

  // Assert
  acts.forEach(x => assert.throws(x, /can't be turned off/))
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
  const lines = gateProblems(output)

  // Assert
  assert.deepEqual(lines, ['- x: stale pin', '- no parser', '  | archive-mechanical: success'])
})

test('gateProblems_NoProblemLine_IsNoVerdict', () => {
  // Arrange
  const outputs = ['', 'TypeError: boom\n', '- note: x: 1 of 2 tasks not done\n']

  // Act
  const problems = outputs.map(x => gateProblems(x))

  // Assert
  assert.deepEqual(problems, outputs.map(() => null))
})
