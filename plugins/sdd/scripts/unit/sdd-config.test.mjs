// sdd-config.mjs: the `sdd` settings in package.json, read strictly.
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { captured, rootWith, SCRIPTS, tempDir } from './helpers.mjs'

const { run, archivedChangeName, commitFlaws, indexFlaws, tracksNodeModules } = await import(pathToFileURL(join(SCRIPTS, 'sdd-config.mjs')).href)

const LINK = 'symbolic link or submodule'
const CONTROL = 'control character in a name'
const SPELLING = 'another spelling of openspec/'
/** A listing as git prints it with -z. @param {string[]} entries */
const listed = entries => entries.map(x => `${x}\0`).join('')
/** The top folder of a commit, as git lists it. @param {string[]} names */
const top = names => listed(names.map(x => `040000 tree a1\t${x}`))
/** Files under openspec/ as \`git ls-tree -r -t\` lists them: in order, each folder before what is in it. @param {string[]} entries */
function under(entries) {
  const paths = entries.map(x => x.split('\t').slice(1).join('\t'))
  const folders = new Set(paths.flatMap(x => x.split('/').slice(0, -1).map((_, i, all) => all.slice(0, i + 1).join('/'))))
  const keyed = [...entries.map((x, i) => [paths[i], x]), ...[...folders].map(x => [`${x}/`, `040000 tree b1\t${x}`])]
  return listed(keyed.sort(([a], [b]) => (a < b ? -1 : 1)).map(([, x]) => x))
}

test('commitFlaws_LinksAndSubmodules_AreNamed', () => {
  // Arrange
  const files = under([
    '160000 commit a1\topenspec/specs/sub',
    '100644 blob a2\topenspec/specs/nav/spec.md',
    '100755 blob a3\topenspec/run.sh',
    '120000 blob a4\topenspec/specs/a b',
  ])

  // Act
  const flaws = commitFlaws(top(['docs', 'openspec-notes', 'openspec']), files)

  // Assert
  assert.deepEqual(flaws, [{ what: LINK, name: 'openspec/specs/a b' }, { what: LINK, name: 'openspec/specs/sub' }])
})

test('commitFlaws_ControlCharacterUnderOpenspec_NamesWhatHasItOnce', () => {
  // Arrange
  const folder = 'openspec/specs/a\n1111\nb'
  const files = under([
    `100644 blob a1\t${folder}/spec.md`,
    `100644 blob a1\t${folder}/.gitattributes`,
    '100644 blob a1\topenspec/specs/nav/tab\t.md',
    '100644 blob a1\topenspec/specs/nav/del\x7f.md',
    '100644 blob a1\topenspec/specs/nav/\xc3\xb3 ok.md',
  ])

  // Act
  const flaws = commitFlaws(top(['Icon\r', 'openspec']), files)

  // Assert
  assert.deepEqual(flaws, [folder, 'openspec/specs/nav/del\x7f.md', 'openspec/specs/nav/tab\t.md'].map(name => ({ what: CONTROL, name })))
})

test('indexFlaws_ControlCharacterUnderOpenspec_NamesTheFolderOnce', () => {
  // Arrange
  const index = listed(['100644 a1 0\tIcon\r', '100644 a1 0\topenspec/specs/a\nb/notes.md', '100644 a1 0\topenspec/specs/a\nb/spec.md'])

  // Act
  const flaws = indexFlaws(index)

  // Assert
  assert.deepEqual(flaws, [{ what: CONTROL, name: 'openspec/specs/a\nb' }])
})

test('commitFlaws_NamesADiskMayTakeForOpenspec_AreNamed', () => {
  // Arrange
  const asBytes = Buffer.from('open\u017fpec', 'utf8').toString('latin1')
  const names = ['OpenSpec', asBytes, 'open\u017fpec']
  const inOrder = [...names, 'openspec', 'openspecs', 'my-openspec'].sort()

  // Act
  const flaws = commitFlaws(top(inOrder))

  // Assert
  assert.deepEqual(flaws, [...names].sort().map(name => ({ what: SPELLING, name })))
})

test('commitFlaws_MalformedCommit_NamesWhatIsWrong', () => {
  // Arrange
  const twice = 'malformed commit, two entries with one name'
  const slash = 'malformed commit, a name with a slash'
  const file = 'openspec/specs/nav/spec.md'
  const files = under([`100644 blob a1\t${file}`, `100644 blob a2\t${file}`])
  const folderTwice = listed(['040000 tree a1\topenspec', '040000 tree a2\topenspec/specs', '040000 tree a3\topenspec/specs'])
  const noFolder = listed(['040000 tree a1\topenspec', `100644 blob a2\t${file}`])

  // Act
  const atTop = commitFlaws(top(['openspec', 'openspec', 'openspec', file]))
  const deeper = [files, folderTwice, noFolder].map(x => commitFlaws(top(['openspec']), x))

  // Assert
  assert.deepEqual(atTop, [{ what: slash, name: file }, { what: twice, name: 'openspec' }])
  assert.deepEqual(deeper, [
    [{ what: twice, name: file }],
    [{ what: twice, name: 'openspec/specs' }],
    [{ what: slash, name: file }],
  ])
})

test('commitFlaws_NamesOutOfGitsOrder_NamesTheFirstOne', () => {
  // Arrange
  const what = "malformed commit, names out of git's order"
  const nested = listed(['040000 tree a1\topenspec', '040000 tree a2\topenspec/specs', '040000 tree a3\topenspec/changes'])

  // Act
  const atTop = commitFlaws(top(['docs', 'scripts', 'openspec', 'a']))
  const deeper = commitFlaws(top(['openspec']), nested)

  // Assert
  assert.deepEqual(atTop, [{ what, name: 'openspec' }])
  assert.deepEqual(deeper, [{ what, name: 'openspec/changes' }])
})

test('commitFlaws_FoldersSortAsIfTheirNameEndedInASlash_IsGitsOrder', () => {
  // Arrange
  const names = listed(['100644 blob a1\tlib.js', '040000 tree a2\tlib', '100644 blob a3\tlib0', '160000 commit a4\tsub', '100644 blob a5\tsub.txt'])
  const files = under(['100644 blob a1\topenspec/specs/nav.md', '100644 blob a2\topenspec/specs/nav/spec.md', '100644 blob a3\topenspec/specs/nav0'])

  // Act
  const flaws = commitFlaws(names, files)

  // Assert
  assert.deepEqual(flaws, [])
})

test('commitFlaws_OtherSpellingsBelowOpenspec_NameEachOnceWhereOpenSpecReads', () => {
  // Arrange
  const kelvin = Buffer.from('tas\u212as.md', 'utf8').toString('latin1')
  const files = under([
    '100644 blob a1\topenspec/Specs/a/spec.md',
    '100644 blob a1\topenspec/Specs/b/spec.md',
    '100644 blob a1\topenspec/CHANGES/x/proposal.md',
    '100644 blob a1\topenspec/changes/Archive/2026-01-01-x/proposal.md',
    '100644 blob a1\topenspec/changes/x/SPECS/nav/spec.md',
    '100644 blob a1\topenspec/changes/x/Tasks.md',
    `100644 blob a1\topenspec/changes/x/${kelvin}`,
    '100644 blob a1\topenspec/changes/x/Base-Pins.json',
    '100644 blob a1\topenspec/changes/x/specs/nav/Spec.md',
    '100644 blob a1\topenspec/specs/deep/er/SPEC.MD',
  ])

  // Act
  const flaws = commitFlaws(top(['openspec']), files)

  // Assert
  assert.deepEqual(flaws.map(x => `${x.what}: ${x.name}`), [
    'another spelling of openspec/changes/: openspec/CHANGES',
    'another spelling of openspec/specs/: openspec/Specs',
    'another spelling of openspec/changes/archive/: openspec/changes/Archive',
    'another spelling of base-pins.json: openspec/changes/x/Base-Pins.json',
    'another spelling of specs/: openspec/changes/x/SPECS',
    'another spelling of tasks.md: openspec/changes/x/Tasks.md',
    'another spelling of spec.md: openspec/changes/x/specs/nav/Spec.md',
    `another spelling of tasks.md: openspec/changes/x/${kelvin}`,
    'another spelling of spec.md: openspec/specs/deep/er/SPEC.MD',
  ])
})

test('commitFlaws_NamesLikeOpenSpecsWhereItReadsNone_AreNoFlaw', () => {
  // Arrange
  const files = under([
    '100644 blob a1\topenspec/specs/Archive/spec.md',
    '100644 blob a1\topenspec/specs/Changes/spec.md',
    '100644 blob a1\topenspec/changes/archive/2026-01-01-x/Tasks.md',
    '100644 blob a1\topenspec/changes/archive/2026-01-01-x/Specs/nav/SPEC.md',
    '100644 blob a1\topenspec/changes/x/notes/Tasks.md',
  ])

  // Act
  const flaws = commitFlaws(top(['openspec']), files)

  // Assert
  assert.deepEqual(flaws, [])
})

test('commitFlaws_NothingWrong_ListsNothing', () => {
  // Arrange
  const files = under(['100644 blob a1\topenspec/specs/nav/spec.md'])

  // Act
  const flaws = [...commitFlaws(''), ...commitFlaws(top(['README.md', 'openspec']), files)]

  // Assert
  assert.deepEqual(flaws, [])
})

test('indexFlaws_UnmergedPath_CountsEverySideOnce', () => {
  // Arrange
  const oneSide = listed(['120000 a1 2\topenspec/specs/nav', '100644 a2 3\topenspec/specs/nav'])
  const bothSides = listed(['120000 a1 2\topenspec/specs/nav', '120000 a2 3\topenspec/specs/nav'])
  const expected = [{ what: LINK, name: 'openspec/specs/nav' }]

  // Act
  const flaws = [indexFlaws(oneSide), indexFlaws(bothSides)]

  // Assert
  assert.deepEqual(flaws, [expected, expected])
})

test('indexFlaws_FilesUnderAnotherSpelling_NameTheFolderOnce', () => {
  // Arrange
  const index = listed(['100644 a1 0\tOpenSpec/a.md', '120000 a2 0\tOpenSpec/b', '120000 a3 0\tdocs/openspec/link', '100644 a4 0\topenspec/a.md'])

  // Act
  const flaws = indexFlaws(index)

  // Assert
  assert.deepEqual(flaws, [{ what: SPELLING, name: 'OpenSpec' }])
})

test('indexFlaws_OtherSpellingBelowOpenspec_IsNamed', () => {
  // Arrange
  const index = listed(['100644 a1 0\topenspec/Specs/nav/spec.md', '100644 a2 0\topenspec/specs/nav/spec.md'])

  // Act
  const flaws = indexFlaws(index)

  // Assert
  assert.deepEqual(flaws, [{ what: 'another spelling of openspec/specs/', name: 'openspec/Specs' }])
})

test('commitFlaws_NamesThatDecodeToOne_NamesTheSecond', () => {
  // Arrange
  const replacement = 'openspec/specs/nav\xef\xbf\xbd/spec.md'
  const invalid = 'openspec/specs/nav\xff/spec.md'
  const both = under([`100644 blob a1\t${replacement}`, `100644 blob a2\t${invalid}`])
  const one = under([`100644 blob a2\t${invalid}`])

  // Act
  const flaws = [both, one].map(x => commitFlaws(top(['openspec']), x))

  // Assert
  assert.deepEqual(flaws, [[{ what: 'two names that read the same', name: 'openspec/specs/nav\xff' }, { what: 'two names that read the same', name: invalid }], []])
})

test('tracksNodeModules_AnySpelling_IsSeenOnlyAtTheTop', () => {
  // Arrange
  const tracking = [['node_modules'], ['Node_Modules', 'openspec']]
  const others = [[], ['openspec', 'node_modules2']]

  // Act
  const answers = [...tracking, ...others].map(x => tracksNodeModules(top(x)))

  // Assert
  assert.deepEqual(answers, [true, true, false, false])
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
