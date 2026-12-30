// Unit tests for sdd-azure-pr.mjs's pure rules: its options, its waits, how az is started, and
// when verify passed. The whole flow, against a stub az: scripts/areas/azure-pr-*.sh.
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { pathToFileURL } from 'node:url'
import { SCRIPTS, tempDir } from './helpers.mjs'

const { findAz, isRefusal, isSignedOut, parse, until, verifyPassed, waitsFrom } = await import(pathToFileURL(join(SCRIPTS, 'sdd-azure-pr.mjs')).href)

/** Two commits, and what verify prints last when it passes for them. */
function verified() {
  const SHA_LENGTH = 40
  const tip = '1'.repeat(SHA_LENGTH)
  const head = '2'.repeat(SHA_LENGTH)
  return { tip, head, success: `- compared base ${tip} with result ${head}\narchive-mechanical: success` }
}

/** The repository the script is in, for findAz: files there are never run. @param {string} repo */
const inRepo = repo => ({ repo, real: (/** @type {string} */ x) => x })

/** @param {string[]} files */
const only = files => (/** @type {string} */ x) => files.includes(x)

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
    ['find', '--default', 'main', '--default', 'main'], ['merge', '--default', 'main'], ...['07', '0', '-1', '7;x', '7 8', '7\n8', ''].map(x => ['merge', '--default', 'main', '--pr', x]),
    ['merge', '--default', 'main', '--pr', '7', '--title', 'x'], ['merge', '--default', 'main', '--pr', '7', '--no-merge', '--no-merge'],
    ...['--no-merge', '--bypass-reviewers'].map(x => ['merge', '--default', 'main', '--pr', '7', '--message', x]),
    ['open', '--default', 'main', '--source', 'archive/x', '--title', 't', '--description-file', 'no such file'],
    ['open', '--default', 'main', '--source', 'archive/x', '--title', 't', '--description-file', SCRIPTS],
    ['open', '--default', 'main', '--source', 'archive/x', '--title', '', '--description-file', join(SCRIPTS, 'bash.mjs')],
  ]

  for (const args of bad) {
    // Act and assert
    assert.throws(() => parse(args), /usage: sdd-azure-pr/, args.join(' '))
  }
})

test('waitsFrom_NothingSet_GivesTheDefaults', () => {
  // Arrange
  const defaults = { poll: 10, merge: 120, policies: 1200, complete: 120, call: 300 }

  // Act
  const waits = waitsFrom({ SDD_AZ_POLL: '' })

  // Assert
  assert.deepEqual(waits, defaults)
})

test('waitsFrom_ValuesAtTheLimits_ReadsEachFromItsOwnSetting', () => {
  // Arrange
  const least = 1
  const most = 86400
  const none = 0
  const padded = 7
  const env = { SDD_AZ_POLL: String(least), SDD_AZ_WAIT_MERGE: String(none), SDD_AZ_WAIT_POLICIES: String(most), SDD_AZ_WAIT_COMPLETE: `00${padded}`, SDD_AZ_WAIT_CALL: String(least) }

  // Act
  const waits = waitsFrom(env)

  // Assert
  assert.deepEqual(waits, { poll: least, merge: none, policies: most, complete: padded, call: least })
})

test('waitsFrom_OutOfRange_NamesTheSetting', () => {
  // Arrange
  const bad = ['0', '-1', '1.5', 'x', '86401', '99999999999999999999']

  for (const name of ['SDD_AZ_POLL', 'SDD_AZ_WAIT_CALL']) {
    for (const value of bad) {
      // Act
      const read = () => waitsFrom({ [name]: value })

      // Assert
      assert.throws(read, new RegExp(`${name} must be a whole number of seconds, at least 1 and at most 86400`), value)
    }
  }
})

test('verifyPassed_ExactSuccessForTheseCommits_IsTrue', () => {
  // Arrange
  const { tip, head, success } = verified()

  // Act
  const passed = verifyPassed(0, `- note: x\n${success}\n\n`, tip, head)

  // Assert
  assert.equal(passed, true)
})

test('verifyPassed_AnythingElse_IsFalse', () => {
  // Arrange
  const { tip, head, success } = verified()
  /** @type {[number, string, string, string][]} */
  const others = [
    [1, success, tip, head],
    [0, success, head, tip],
    [0, `${success}\nmore`, tip, head],
    [0, `${success}\r`, tip, head],
    [0, 'archive-mechanical: success', tip, head],
    [0, '', tip, head],
  ]

  for (const args of others) {
    // Act
    const passed = verifyPassed(...args)

    // Assert
    assert.equal(passed, false, JSON.stringify(args))
  }
})

test('findAz_InstalledByTheMsi_StartsItsPythonInUtf8Mode', () => {
  // Arrange
  const exists = only(['C:\\Azure CLI\\wbin\\az', 'C:\\Azure CLI\\wbin\\az.cmd', 'C:\\Azure CLI\\python.exe'])

  // Act
  const az = findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { Path: 'C:\\Windows;"C:\\Azure CLI\\wbin"' }, exists })

  // Assert
  assert.deepEqual(az, { command: 'C:\\Azure CLI\\python.exe', args: ['-X', 'utf8', '-IBm', 'azure.cli'], env: { AZ_INSTALLER: 'MSI' } })
})

test('findAz_AnAzExe_StartsIt', () => {
  // Arrange
  const exe = 'C:\\tools\\az.exe'

  // Act
  const az = findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { PATH: 'C:\\tools' }, exists: only([exe]) })

  // Assert
  assert.deepEqual(az, { command: exe, args: [], env: {} })
})

test('findAz_OnlyABashScript_RunsItInGitBash', () => {
  // Arrange
  const exists = only(['C:\\Git\\cmd\\git.exe', 'C:\\Git\\bin\\bash.exe', 'C:\\tools\\az'])

  // Act
  const az = findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { PATH: 'C:\\Git\\cmd;C:\\tools' }, exists })

  // Assert
  assert.equal(az.command, 'C:\\Git\\bin\\bash.exe')
  assert.deepEqual(az.args, ['-c', 'eval "$SDD_AZ_START"'])
  assert.equal(az.script, 'C:/tools/az')
  assert.equal(az.env.MSYS2_ARG_CONV_EXCL, '*')
})

test('findAz_InstalledButNotStartable_SaysSo', () => {
  // Arrange
  const installs = ['C:\\tools\\az', 'C:\\tools\\az.cmd']

  for (const file of installs) {
    // Act
    const find = () => findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { PATH: 'C:\\tools' }, exists: only([file]) })

    // Assert
    assert.throws(find, x => x instanceof Error && x.message.includes(`az is installed (${file}), but can't be started`), file)
  }
})

test('findAz_OnlyBashIsInTheRepository_DoesNotRunIt', () => {
  // Arrange
  const exists = only(['C:\\tools\\az', 'C:\\repo\\bin\\bash.exe'])

  // Act
  const find = () => findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { PATH: 'C:\\repo\\bin;C:\\tools' }, exists })

  // Assert
  assert.throws(find, /can't be started from here/)
})

test('findAz_NotStartableThenStartable_StartsTheSecond', () => {
  // Arrange
  const exe = 'C:\\b\\az.exe'

  // Act
  const az = findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { PATH: 'C:\\a;C:\\b' }, exists: only(['C:\\a\\az.cmd', exe]) })

  // Assert
  assert.equal(az.command, exe)
})

test('findAz_OnlyInARelativeFolder_IsNotFoundOnWindows', () => {
  // Arrange
  const env = { PATH: '.;tools' }

  // Act
  const az = findAz({ ...inRepo('C:\\repo'), platform: 'win32', env, exists: () => true })

  // Assert
  assert.equal(az, null)
})

test('findAz_InTheRepositoryAndElsewhere_StartsTheOther', () => {
  // Arrange
  const cases = [
    { platform: 'win32', repo: 'C:\\repo', path: 'C:\\Repo\\bin;C:\\x\\node_modules\\.bin;C:\\tools', name: 'az.exe', dirs: ['C:\\Repo\\bin', 'C:\\x\\node_modules\\.bin', 'C:\\tools'], want: 'C:\\tools\\az.exe' },
    { platform: 'linux', repo: '/repo', path: '.::/repo/bin:/x/node_modules/.bin:/tools', name: 'az', dirs: ['/repo/bin', '/x/node_modules/.bin', '/tools'], want: '/tools/az' },
  ]

  for (const { platform, repo, path, name, dirs, want } of cases) {
    const sep = platform === 'win32' ? '\\' : '/'

    // Act
    const az = findAz({ ...inRepo(repo), platform, env: { PATH: path }, exists: only(dirs.map(x => `${x}${sep}${name}`)) })

    // Assert
    assert.equal(az.command, want)
  }
})

test('findAz_OnlyInTheRepository_SaysItIsNeverRun', () => {
  // Arrange
  const planted = '/repo/bin/az'

  // Act
  const find = () => findAz({ ...inRepo('/repo'), platform: 'linux', env: { PATH: '/repo/bin' }, exists: only([planted]) })

  // Assert
  assert.throws(find, x => x instanceof Error && x.message.includes(`the only az on PATH is ${planted}`))
})

test('isRefusal_AzureDevOpsSaidNo_IsTrue', () => {
  // Arrange
  const refusals = [
    'ERROR: Conflict({"$id":"1","message":"TF401192: The source branch has been modified","typeKey":"GitPullRequestStaleException"})',
    'WARNING: x\nERROR: Bad Request({"message":"TF401398: The pull request cannot be activated"})',
    ...['Bad Request', 'Unauthorized', 'Forbidden', 'Not Found', 'Method Not Allowed', 'Conflict', 'Gone', 'Precondition Failed', 'Unsupported Media Type', 'Unprocessable Entity']
      .map(x => `ERROR: ${x}({"message":"no","typeKey":"X"})`),
    'ERROR: Forbidden({"message":"needs approvals","typeKey":"GitPullRequestUpdateRejectedByPolicyException"})',
  ]

  for (const said of refusals) {
    // Act
    const refused = isRefusal(said)

    // Assert
    assert.equal(refused, true, said)
  }
})

test('isRefusal_AnythingElse_IsFalse', () => {
  // Arrange
  const others = [
    '', "ERROR: ('Connection aborted.', RemoteDisconnected('Remote end closed connection without response'))",
    'stopped by SIGKILL\n', 'ERROR: Conflict(<html>a proxy said so</html>)', 'ERROR: TF401192: The source branch has been modified',
    ...['Internal Server Error', 'Bad Gateway', 'Service Unavailable', 'Gateway Timeout', 'Gateway Time-out', 'Request Timeout', 'Too Many Requests', 'An unknown reason']
      .map(x => `ERROR: ${x}({"message":"TF400733: The request has been canceled","typeKey":"X"})`),
  ]

  for (const said of others) {
    // Act
    const refused = isRefusal(said)

    // Assert
    assert.equal(refused, false, said)
  }
})

test('isSignedOut_AzHasNoToken_IsTrue', () => {
  // Arrange
  const texts = [
    "WARNING: x\nERROR: Please run 'az login' to setup account.\n",
    'ERROR: AADSTS700082: The refresh token has expired due to inactivity.\nTo re-authenticate, please run:\naz login\n',
    "ERROR: User 'someone@example.com' does not exist in MSAL token cache. Run `az login`.",
    "ERROR: Can't find token from MSAL cache.",
  ]

  for (const said of texts) {
    // Act
    const signedOut = isSignedOut(said)

    // Assert
    assert.equal(signedOut, true, said)
  }
})

test('isSignedOut_AnythingElse_IsFalse', () => {
  // Arrange
  const texts = [
    '', 'ERROR: Unauthorized({"message":"Please run az login","typeKey":"X"})',
    "ERROR: ('Connection aborted.', RemoteDisconnected('AADSTS1: x'))",
  ]

  for (const said of texts) {
    // Act
    const signedOut = isSignedOut(said)

    // Assert
    assert.equal(signedOut, false, said)
  }
})

test('findAz_AWindowsScriptThatLinksIntoTheRepository_IsNeverStarted', () => {
  // Arrange
  const bash = 'C:\\Program Files\\Git\\bin\\bash.exe'
  const cases = [
    { linked: 'C:\\cli\\wbin\\az.cmd', files: ['C:\\cli\\python.exe'] },
    { linked: 'C:\\cli\\wbin\\az', files: [bash] },
  ]

  for (const { linked, files } of cases) {
    const real = (/** @type {string} */ x) => (x === linked ? 'C:\\repo\\planted' : x)
    const env = { PATH: 'C:\\cli\\wbin', ProgramFiles: 'C:\\Program Files' }

    // Act
    const find = () => findAz({ repo: 'C:\\repo', real, platform: 'win32', env, exists: only([linked, ...files]) })

    // Assert
    assert.throws(find, x => x instanceof Error && x.message.includes(`the only az on PATH is ${linked}`), linked)
  }
})

test('findAz_OnPathElsewhere_IsAz', () => {
  // Arrange
  const env = { PATH: '/bin:/opt/az' }

  // Act
  const az = findAz({ ...inRepo('/repo'), platform: 'linux', env, exists: only(['/opt/az/az']) })

  // Assert
  assert.deepEqual(az, { command: '/opt/az/az', args: [], env: {} })
})

test('findAz_NotOnPathElsewhere_IsNull', () => {
  // Arrange
  const envs = [{ PATH: '/bin' }, {}]

  for (const env of envs) {
    // Act
    const az = findAz({ ...inRepo('/repo'), platform: 'linux', env, exists: only([]) })

    // Assert
    assert.equal(az, null)
  }
})

test('findAz_AFileThatLinksIntoTheRepository_IsNeverStarted', () => {
  // Arrange
  const cases = [
    { platform: 'win32', repo: 'C:\\repo', path: 'C:\\out;C:\\tools', planted: 'C:\\out\\az.exe', target: 'C:\\repo\\az.exe', want: 'C:\\tools\\az.exe' },
    { platform: 'linux', repo: '/repo', path: '/out:/tools', planted: '/out/az', target: '/repo/bin/az', want: '/tools/az' },
  ]

  for (const { platform, repo, path, planted, target, want } of cases) {
    const real = (/** @type {string} */ x) => (x === planted ? target : x)
    const find = (/** @type {string[]} */ files) => findAz({ repo, real, platform, env: { PATH: path }, exists: only(files) })

    // Act
    const az = find([planted, want])

    // Assert
    assert.equal(az.command, want)
    assert.throws(() => find([planted]), x => x instanceof Error && x.message.includes(`the only az on PATH is ${planted}`))
  }
})

test('findAz_AFolderThatLinksIntoTheRepository_IsNeverStarted', () => {
  // Arrange
  const cases = [
    { platform: 'win32', repo: 'C:\\repo', dir: 'C:\\link', target: 'C:\\repo\\bin', file: 'C:\\link\\az.exe' },
    { platform: 'linux', repo: '/repo', dir: '/link', target: '/repo/bin', file: '/link/az' },
  ]

  for (const { platform, repo, dir, target, file } of cases) {
    const real = (/** @type {string} */ x) => x.replace(dir, () => target)

    // Act
    const find = () => findAz({ repo, real, platform, env: { PATH: dir }, exists: only([file]) })

    // Assert
    assert.throws(find, x => x instanceof Error && x.message.includes(`the only az on PATH is ${file}`))
  }
})

test('findAz_TheInstallersPythonLinksIntoTheRepository_DoesNotStartIt', () => {
  // Arrange
  const python = 'C:\\Azure CLI\\python.exe'
  const real = (/** @type {string} */ x) => (x === python ? 'C:\\repo\\python.exe' : x)

  // Act
  const find = () => findAz({ repo: 'C:\\repo', real, platform: 'win32', env: { PATH: 'C:\\Azure CLI\\wbin' }, exists: only(['C:\\Azure CLI\\wbin\\az.cmd', python]) })

  // Assert
  assert.throws(find, /can't be started from here/)
})

test('findAz_OnlyInTheRepositoryOnWindows_SaysItIsNeverRun', () => {
  // Arrange
  const planted = ['C:\\repo\\bin\\az', 'C:\\repo\\bin\\az.cmd', 'C:\\repo\\bin\\az.exe', 'C:\\x\\node_modules\\.bin\\az.cmd']

  for (const file of planted) {
    // Act
    const find = () => findAz({ ...inRepo('C:\\repo'), platform: 'win32', env: { PATH: 'C:\\repo\\bin;C:\\x\\node_modules\\.bin' }, exists: only([file]) })

    // Assert
    assert.throws(find, x => x instanceof Error && x.message.includes(`the only az on PATH is ${file}`), file)
  }
})

test('until_SlowAttempts_CountTowardsTheWait', async () => {
  // Arrange
  const most = 0.2
  const poll = 0.1
  const attemptMs = 150
  const mostAttempts = 2 // counting only the pauses, it would make three
  let attempts = 0
  const attempt = async () => {
    attempts++
    await new Promise(done => setTimeout(done, attemptMs))
    return { timeout: ['- still waiting'] }
  }

  // Act
  const waiting = until(most, poll, attempt)

  // Assert
  await assert.rejects(waiting, x => x instanceof Error && 'state' in x && x.state === 'timeout')
  assert.ok(attempts <= mostAttempts, `${attempts} attempts`)
})

test('until_NoWait_TriesOnce', async () => {
  // Arrange
  const noWait = 0
  const poll = 1
  const once = 1
  let attempts = 0

  // Act
  const waiting = until(noWait, poll, async () => { attempts++; return { timeout: [] } })

  // Assert
  await assert.rejects(waiting, x => x instanceof Error && 'state' in x && x.state === 'timeout')
  assert.equal(attempts, once)
})

test('until_DoneOnALaterAttempt_GivesItsResult', async () => {
  // Arrange
  const most = 30
  const poll = 0.01
  const doneOn = 3
  let attempts = 0

  // Act
  const result = await until(most, poll, async () => (++attempts === doneOn ? { done: 'x' } : { timeout: [] }))

  // Assert
  assert.equal(result, 'x')
})
