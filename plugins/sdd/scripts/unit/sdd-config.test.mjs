// sdd-config.mjs: the `sdd` settings in package.json, read strictly.
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { captured, rootWith, SCRIPTS, tempDir } from './helpers.mjs'

const { run, archivedChangeName, specialEntries, treeEntries } = await import(pathToFileURL(join(SCRIPTS, 'sdd-config.mjs')).href)

test('specialEntries_LinksAndSubmodules_AreTheOnlyOnesListed', () => {
  // Arrange
  const listing = [
    '160000 commit a1\topenspec/specs/sub',
    '100644 blob a2\topenspec/specs/nav/spec.md',
    '100755 blob a3\topenspec/run.sh',
    '120000 blob a4\topenspec/specs/a\tb\nc',
  ].map(x => `${x}\0`).join('')

  // Act
  const special = specialEntries(treeEntries(listing))

  // Assert
  assert.deepEqual(special, ['openspec/specs/a\tb\nc', 'openspec/specs/sub'])
})

test('specialEntries_EmptyListing_ListsNothing', () => {
  // Arrange
  const listing = ''

  // Act
  const special = specialEntries(treeEntries(listing))

  // Assert
  assert.deepEqual(special, [])
})

test('run_unknownCommand_exitsUsage', () => {
  // Arrange
  const EXIT_USAGE = 2
  const c = captured()

  // Act
  const code = run(['nonsense'], c.io)

  // Assert
  assert.equal(code, EXIT_USAGE)
  assert.match(c.err.join('\n'), /^usage: sdd-config\.mjs/)
})

test('run_unknownSetting_exitsInvalidNamingIt', t => {
  // Arrange
  const EXIT_INVALID = 3
  const c = captured()
  const root = rootWith(t, { pinz: false })

  // Act
  const code = run(['--root', root, 'pins'], c.io)

  // Assert
  assert.equal(code, EXIT_INVALID)
  assert.ok(c.err.some(x => x.includes('sdd.pinz is not an sdd setting')), c.all().join('\n'))
})

// Each bad setting, and the message that must name it.
for (const [settings, message] of [
  [{ host: 'gitlab' }, 'sdd.host must be "github" or "azure-devops"'],
  [{ host: 'azure-devops', statuses: true }, 'sdd.statuses is GitHub only'],
  [{ host: 'azure-devops', archiveVerdicts: [{ workflow: '.github/workflows/x.yml', line: 'x' }] }, 'sdd.archiveVerdicts is GitHub only'],
  [{ archiveBypassReviewers: true }, 'sdd.archiveBypassReviewers is Azure DevOps only'],
  [{ host: 'azure-devops', archiveBypassReviewers: 'yes' }, 'archiveBypassReviewers must be true or false'],
  [{ host: 'azure-devops', specDiffComment: false }, 'sdd.specDiffComment false is GitHub only'],
]) {
  test(`run_hostSetting_${Object.keys(settings).join('+')}_exitsInvalidNamingIt`, t => {
    // Arrange
    const EXIT_INVALID = 3
    const c = captured()
    const root = rootWith(t, settings)

    // Act
    const code = run(['--root', root, '--json'], c.io)

    // Assert
    assert.equal(code, EXIT_INVALID)
    assert.ok(c.all().some(x => x.includes(message)), c.all().join('\n'))
  })
}

test('run_githubOnlySettingOffAmongDefaults_exitsInvalid', t => {
  // Arrange
  const EXIT_INVALID = 3
  const c = captured()
  const root = rootWith(t, { host: 'azure-devops', specDiffComment: false, statuses: false, archiveVerdicts: [] })

  // Act
  const code = run(['--root', root, '--json'], c.io)

  // Assert
  assert.equal(code, EXIT_INVALID)
})

// A host-only setting at its default says nothing the other host can't honor: accepted, the
// same rule for every one of them.
for (const settings of [
  { host: 'azure-devops', statuses: false, archiveVerdicts: [], archiveBypassReviewers: false, specDiffComment: true },
  { host: 'github', archiveBypassReviewers: false },
]) {
  test(`run_hostOnlySettingsAtDefaults_${settings.host}_accepted`, t => {
    // Arrange
    const EXIT_OK = 0
    const c = captured()
    const root = rootWith(t, settings)

    // Act
    const code = run(['--root', root, '--json'], c.io)

    // Assert
    assert.equal(code, EXIT_OK, c.all().join('\n'))
  })
}

test('run_archiveBypassReviewersOnAzure_printsTrue', t => {
  // Arrange
  const EXIT_OK = 0
  const c = captured()
  const root = rootWith(t, { host: 'azure-devops', archiveBypassReviewers: true })

  // Act
  const code = run(['--root', root, 'archiveBypassReviewers'], c.io)

  // Assert
  assert.equal(code, EXIT_OK)
  assert.deepEqual(c.out, ['true'])
})

test('run_rootWithoutADirectory_exitsUsage', () => {
  // Arrange
  const EXIT_USAGE = 2
  const c = captured()

  // Act
  const code = run(['--root'], c.io)

  // Assert
  assert.equal(code, EXIT_USAGE)
})

test('run_tools_printsThemCommaSeparated', t => {
  // Arrange
  const EXIT_OK = 0
  const c = captured()
  const root = rootWith(t, { tools: ['claude', 'opencode', 'claude'] })

  // Act
  const code = run(['--root', root, 'tools'], c.io)

  // Assert
  assert.equal(code, EXIT_OK, c.all().join('\n'))
  assert.deepEqual(c.out, ['claude,opencode'])
})

test('run_archiveVerdicts_printsWorkflowTabLine', t => {
  // Arrange
  const EXIT_OK = 0
  const c = captured()
  const root = rootWith(t, { archiveVerdicts: [{ workflow: '.github/workflows/x.yml', line: 'openspec/archive-mechanical' }] })

  // Act
  const code = run(['--root', root, 'archiveVerdicts'], c.io)

  // Assert
  assert.equal(code, EXIT_OK, c.all().join('\n'))
  assert.deepEqual(c.out, ['.github/workflows/x.yml\topenspec/archive-mechanical'])
})

test('run_packageJsonNotJson_exitsInvalid', t => {
  // Arrange
  const EXIT_INVALID = 3
  const c = captured()
  const root = tempDir(t)
  writeFileSync(join(root, 'package.json'), '{')

  // Act
  const code = run(['--root', root, '--json'], c.io)

  // Assert
  assert.equal(code, EXIT_INVALID)
  assert.ok(c.err.some(x => x.includes('package.json is not valid JSON')), c.all().join('\n'))
})

test('archivedChangeName_realDatePrefix_givesTheChange', () => {
  // Arrange
  const folders = ['2026-03-04-add-x', '2024-02-29-add-x', '2000-02-29-add-x']

  for (const folder of folders) {
    // Act
    const name = archivedChangeName(folder, new Set(), 'default')

    // Assert
    assert.equal(name, 'add-x', folder)
  }
})

test('archivedChangeName_activeChangeNamedWithADate_isTheWholeFolderName', () => {
  // Arrange
  const folder = '2026-03-04-add-x'

  // Act
  const active = archivedChangeName(folder, new Set([folder, 'add-x']), 'default')
  const refusedByRule = archivedChangeName(folder, new Set([folder]), 'lowercase')

  // Assert
  assert.equal(active, folder)
  assert.equal(refusedByRule, 'add-x')
})

test('archivedChangeName_impossibleDatePrefix_isNotAnArchiveFolder', () => {
  // Arrange
  const folders = ['9999-99-99-add-x', '2026-13-01-add-x', '2026-00-10-add-x', '2026-04-31-add-x', '2026-02-29-add-x', '1900-02-29-add-x', '2026-01-00-add-x']

  for (const folder of folders) {
    // Act
    const name = archivedChangeName(folder, new Set(), 'default')

    // Assert
    assert.equal(name, null, folder)
  }
})
