// Unit tests for sdd-azure-pr.mjs's pure rules: its options, its waits, how az is started, and
// when verify passed. The whole flow, against a stub az: scripts/areas/azure-pr-*.sh.
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { SCRIPTS, tempDir } from './helpers.mjs'

const { findAz, parse, verifyPassed, waitsFrom } = await import(pathToFileURL(join(SCRIPTS, 'sdd-azure-pr.mjs')).href)

const TIP = '1'.repeat(40)
const HEAD = '2'.repeat(40)
const SUCCESS = `- compared base ${TIP} with result ${HEAD}\narchive-mechanical: success`

test('parse_AllMergeOptions_ReadsEach', () => {
  // Act
  const opts = parse(['merge', '--default', 'main', '--pr', '7', '--message', '--odd', '--no-merge', '--bypass-reviewers'])

  // Assert
  assert.equal(opts.pr, '7')
  assert.equal(opts.message, '--odd')
  assert.equal(opts.noMerge, true)
  assert.equal(opts.bypassReviewers, true)
})

test('parse_OpenWithADescriptionFile_ReadsIt', t => {
  // Arrange
  const file = join(tempDir(t), 'body.md')
  writeFileSync(file, 'x')

  // Act
  const opts = parse(['open', '--default', 'main', '--source', 'archive/x', '--title', '/c/x', '--description-file', file])

  // Assert
  assert.equal(opts.title, '/c/x')
  assert.equal(opts.descriptionFile, file)
})

test('parse_BadArguments_IsAUsageError', () => {
  // Arrange
  const bad = [
    [], ['bogus'], ['find'], ['find', '--default'], ['find', '--default', 'a..b'], ['find', '--default', 'main', '--pr', '7'],
    ['find', '--default', 'main', '--default', 'main'], ['merge', '--default', 'main'], ['merge', '--default', 'main', '--pr', '07'],
    ['merge', '--default', 'main', '--pr', '7', '--title', 'x'], ['merge', '--default', 'main', '--pr', '7', '--no-merge', '--no-merge'],
    ['open', '--default', 'main', '--source', 'archive/x', '--title', 't', '--description-file', 'no such file'],
  ]

  for (const args of bad) {
    // Act and assert
    assert.throws(() => parse(args), /usage: sdd-azure-pr/, args.join(' '))
  }
})

test('waitsFrom_NothingSet_GivesTheDefaults', () => {
  assert.deepEqual(waitsFrom({ SDD_AZ_POLL: '' }), { poll: 10, merge: 120, policies: 1200, complete: 120 })
})

test('waitsFrom_OutOfRange_NamesTheSetting', () => {
  for (const value of ['0', '-1', '1.5', 'x', '86401', '99999999999999999999']) {
    assert.throws(() => waitsFrom({ SDD_AZ_POLL: value }), /SDD_AZ_POLL must be a whole number of seconds, at least 1 and at most 86400/, value)
  }
})

test('verifyPassed_ExactSuccessForTheseCommits_IsTrue', () => {
  assert.equal(verifyPassed(0, `- note: x\n${SUCCESS}\n\n`, TIP, HEAD), true)
})

test('verifyPassed_AnythingElse_IsFalse', () => {
  assert.equal(verifyPassed(1, SUCCESS, TIP, HEAD), false)
  assert.equal(verifyPassed(0, SUCCESS, HEAD, TIP), false)
  assert.equal(verifyPassed(0, `${SUCCESS}\nmore`, TIP, HEAD), false)
  assert.equal(verifyPassed(0, `${SUCCESS}\r`, TIP, HEAD), false)
  assert.equal(verifyPassed(0, 'archive-mechanical: success', TIP, HEAD), false)
  assert.equal(verifyPassed(0, '', TIP, HEAD), false)
})

/** @param {string[]} files */
const only = files => (/** @type {string} */ x) => files.includes(x)

test('findAz_InstalledByTheMsi_StartsItsPython', () => {
  // Arrange
  const exists = only(['C:\\Azure CLI\\wbin\\az', 'C:\\Azure CLI\\wbin\\az.cmd', 'C:\\Azure CLI\\python.exe'])

  // Act
  const az = findAz({ platform: 'win32', env: { Path: 'C:\\Windows;"C:\\Azure CLI\\wbin"' }, exists })

  // Assert
  assert.deepEqual(az, { command: 'C:\\Azure CLI\\python.exe', args: ['-IBm', 'azure.cli'], env: { AZ_INSTALLER: 'MSI' } })
})

test('findAz_OnlyABashScript_RunsItInGitBash', () => {
  // Arrange
  const exists = only(['C:\\Git\\cmd\\git.exe', 'C:\\Git\\bin\\bash.exe', 'C:\\tools\\az'])

  // Act
  const az = findAz({ platform: 'win32', env: { PATH: 'C:\\Git\\cmd;C:\\tools' }, exists })

  // Assert
  assert.equal(az.command, 'C:\\Git\\bin\\bash.exe')
  assert.equal(az.script, 'C:/tools/az')
  assert.equal(az.env.MSYS2_ARG_CONV_EXCL, '*')
})

test('findAz_OnlyInARelativeFolder_IsNotFoundOnWindows', () => {
  assert.equal(findAz({ platform: 'win32', env: { PATH: '.;tools' }, exists: () => true }), null)
})

test('findAz_Elsewhere_IsAzFromPath', () => {
  assert.deepEqual(findAz({ platform: 'linux', env: { PATH: '/bin:/opt/az' }, exists: only(['/opt/az/az']) }), { command: 'az', args: [], env: {} })
  assert.equal(findAz({ platform: 'linux', env: { PATH: '/bin' }, exists: () => false }), null)
  assert.equal(findAz({ platform: 'linux', env: {}, exists: only([]) }), null)
})
