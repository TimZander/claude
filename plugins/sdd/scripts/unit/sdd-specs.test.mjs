// sdd-specs.mjs's pure helpers. Pins, the gate and the main-spec diff need git and the OpenSpec
// parsers: test_sdd.sh covers those.
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { SCRIPTS } from './helpers.mjs'

const { clean } = await import(pathToFileURL(join(SCRIPTS, 'sdd-specs.mjs')).href)

test('clean_tab_becomesASpace', () => {
  // Act
  const got = clean('a\tb')

  // Assert
  assert.equal(got, 'a b')
})

test('clean_loggingCommands_breaksThem', () => {
  // Act
  const got = clean('##vso[task.complete] ##VsO[x] ##[group] ::error::')

  // Assert
  assert.ok(!/##vso\[|##\[|::/i.test(got), got)
})
