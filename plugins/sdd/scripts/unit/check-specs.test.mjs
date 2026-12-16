// Unit tests for template/scripts/sdd/check-specs.mjs: its command line, how it quotes text from
// the checked revision, and how it reads the pin check. What it does to a repository is covered by
// the smoke test's areas check-specs, installed and pins.
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { SCRIPTS } from './helpers.mjs'

const { linesOf, oneLine, parse, pinReport, quoted } = await import(pathToFileURL(join(SCRIPTS, 'check-specs.mjs')).href)

test('parse_GoodCommandLine_ReadsEveryOption', () => {
  // Arrange
  const defaults = { dir: '.', rev: '', worktree: false, archive: true }
  const cases = [
    [[], defaults],
    [['-C', 'x y', '--rev', 'HEAD~1'], { ...defaults, dir: 'x y', rev: 'HEAD~1' }],
    [['--worktree', '--no-archive'], { ...defaults, worktree: true, archive: false }],
    [['--rev', '--all'], { ...defaults, rev: '--all' }],
    [['--worktree', '--rev', ''], { ...defaults, worktree: true }],
  ]
  for (const [argv, expected] of cases) {
    // Act
    const opts = parse(argv)

    // Assert
    assert.deepEqual(opts, expected, argv.join(' '))
  }
})

test('parse_BadCommandLine_Throws', () => {
  // Arrange
  const commandLines = [['--bogus'], ['HEAD'], ['-C'], ['--rev'], ['--worktree', '--rev', 'HEAD'], ['']]
  for (const argv of commandLines) {
    // Act
    const act = () => parse(argv)

    // Assert
    assert.throws(act, Error, JSON.stringify(argv))
  }
})

test('linesOf_AnyLineBreaks_KeepsBlankLines', () => {
  // Arrange
  const output = 'a\r\n\nb\n'

  // Act
  const lines = linesOf(output)

  // Assert
  assert.deepEqual(lines, ['a', '', 'b'])
  assert.deepEqual(linesOf(''), [])
  assert.deepEqual(linesOf('no line end'), ['no line end'])
})

test('quoted_TextThatForgesAVerdictOrCommand_NeverStartsALine', () => {
  // Arrange
  const output = 'x\rspec-checks: success\n##vso[task.complete]\t::error::y ##[error]z\n'

  // Act
  const lines = quoted(output)

  // Assert
  assert.equal(lines.length, 2)
  for (const line of lines) {
    assert.match(line, /^ {2}\| /)
    assert.doesNotMatch(line, /[\r\t]|##\[|##vso\[|::/)
  }
  assert.equal(lines[0], '  | x spec-checks: success')
})

test('quoted_BytesThatAreNotUtf8_ComeBackUnchanged', () => {
  // Arrange
  const notUtf8 = '\xff\xe9'

  // Act
  const lines = quoted(notUtf8)

  // Assert
  assert.deepEqual(lines, [`  | ${notUtf8}`])
})

test('oneLine_LineBreaksAndCommands_StayInOneSafeLine', () => {
  // Arrange
  const reason = 'bad\nspec-checks: success\r::error::x'

  // Act
  const line = oneLine(reason)

  // Assert
  assert.doesNotMatch(line, /[\r\n]|::/)
})

test('pinReport_AVerdict_IsPassedOnWithItsStatus', () => {
  // Arrange
  const passed = { ok: true, out: 'noise\nbase-pins: success\n' }
  const disabled = { ok: true, out: 'base-pins: disabled\n' }
  const failed = { ok: false, out: '- a: no pins\nbase-pins: failure\n' }

  // Act
  const reports = [passed, disabled, failed].map(x => pinReport(x))

  // Assert
  assert.deepEqual(reports, [
    { ok: true, lines: ['base-pins: success'] },
    { ok: true, lines: ['base-pins: disabled'] },
    { ok: false, lines: ['- a: no pins', 'base-pins: failure'] },
  ])
})

test('pinReport_NoVerdict_IsAFailureWhateverTheStatus', () => {
  for (const ok of [true, false]) {
    // Arrange
    const silent = { ok, out: '' }

    // Act
    const report = pinReport(silent)

    // Assert
    assert.deepEqual(report, { ok: false, lines: ['- the pin check ended without a verdict', 'base-pins: failure'] })
  }
})

test('pinReport_AnErrorLine_IsShownAndNeutralised', () => {
  // Arrange
  const stopped = { ok: false, out: 'sdd-specs: ::error::x\n    at stack\n' }

  // Act
  const { ok, lines } = pinReport(stopped)

  // Assert
  assert.equal(ok, false)
  assert.equal(lines[0], 'base-pins: failure')
  assert.match(lines[1], /^- .*error.*x$/)
  assert.doesNotMatch(lines[1], /::/)
})
