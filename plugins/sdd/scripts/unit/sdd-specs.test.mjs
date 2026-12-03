// sdd-specs.mjs's pure helpers. Pins, the gate and the main-spec diff need git and the OpenSpec
// parsers: test_sdd.sh covers those.
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { SCRIPTS } from './helpers.mjs'

const { clean } = await import(pathToFileURL(join(SCRIPTS, 'sdd-specs.mjs')).href)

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
