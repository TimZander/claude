// sdd-azure.mjs, through its command line (run): the rules /sdd:archive-pr applies to an Azure
// DevOps archive PR, each fed the JSON az prints. No az, no network.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { captured, rootWith, SCRIPTS, tempDir } from './helpers.mjs'

const { run } = await import(pathToFileURL(join(SCRIPTS, 'sdd-azure.mjs')).href)

const sha_a = '1111111111111111111111111111111111111111'
const sha_b = '2222222222222222222222222222222222222222'
// The target commit a PR's merge was computed against (lastMergeTargetCommit).
const tgt_a = '3333333333333333333333333333333333333333'
const REPO_ID = 'aaaaaaaa-0000-0000-0000-000000000001'
const PROJ_ID = 'bbbbbbbb-0000-0000-0000-000000000002'
// Policy type ids.
const MR = 'fa4e907d-c16b-4a4c-9dfa-4906e5d171dd'
const BUILD = '0609b952-1397-4640-95ec-e00a01b2c241'
const MS = 'fa4e907d-c16b-4a4c-9dfa-4916e5d171ab'
const RR = 'fd2167ab-b0be-447a-8ec8-39368250530e'
const STATUS_POLICY = 'cbdc66da-9728-4af8-aada-9a5a32e4a226'

const has = (/** @type {string[]} */ lines, /** @type {string} */ text) => lines.some(x => x.includes(text))

// --- remote --------------------------------------------------------------------------------------

for (const [url, want] of [
  ['https://dev.azure.com/org/My%20Project/_git/My%20Repo', { organization: 'https://dev.azure.com/org', project: 'My Project', repository: 'My Repo' }],
  ['https://org@dev.azure.com/org/Proj/_git/repo', { organization: 'https://dev.azure.com/org', project: 'Proj', repository: 'repo' }],
  ['https://org.visualstudio.com/DefaultCollection/Proj/_git/repo', { organization: 'https://org.visualstudio.com', project: 'Proj', repository: 'repo' }],
  ['git@ssh.dev.azure.com:v3/org/Proj/repo', { organization: 'https://dev.azure.com/org', project: 'Proj', repository: 'repo' }],
  ['org@vs-ssh.visualstudio.com:v3/org/Proj/repo', { organization: 'https://dev.azure.com/org', project: 'Proj', repository: 'repo' }],
  ['ssh://git@ssh.dev.azure.com:22/v3/org/Proj/repo', { organization: 'https://dev.azure.com/org', project: 'Proj', repository: 'repo' }],
  ['https://dev.azure.com/org/_git/repo', { organization: 'https://dev.azure.com/org', project: 'repo', repository: 'repo' }],
  ['https://org.visualstudio.com/DefaultCollection/_git/repo', { organization: 'https://org.visualstudio.com', project: 'repo', repository: 'repo' }],
  ['https://org.visualstudio.com/_git/repo', { organization: 'https://org.visualstudio.com', project: 'repo', repository: 'repo' }],
  ['https://ORG.VisualStudio.com/Proj/_git/repo.git', { organization: 'https://org.visualstudio.com', project: 'Proj', repository: 'repo' }],
]) {
  test(`run_remote_${url}_printsItsParts`, () => {
    // Arrange
    const EXIT_OK = 0
    const c = captured()

    // Act
    const code = run(['remote', url], c.io)

    // Assert
    assert.equal(code, EXIT_OK, c.all().join('\n'))
    assert.deepEqual(c.out, [JSON.stringify(want)])
  })
}

// Hosts anywhere but the host, and names that could break an argument, are refused.
for (const url of ['https://evil/x@ssh.dev.azure.com:v3/a/b/c', 'https://foodev.azure.com/org/p/_git/r',
  'https://git.example.com/dev.azure.com/org/p/_git/r', 'https://dev.azure.com/org/a%2Fb/_git/r',
  'https://dev.azure.com/org/p/_git/r?x=1', 'https://dev.azure.com/org/p/_git/%0Ar', 'http://dev.azure.com/org/p/_git/r',
  'https://org.visualstudio.com/Coll/Proj/_git/r', 'https://github.com/o/r.git']) {
  test(`run_remote_${url}_refused`, () => {
    // Arrange
    const EXIT_REFUSED = 1
    const c = captured()

    // Act
    const code = run(['remote', url], c.io)

    // Assert
    assert.equal(code, EXIT_REFUSED)
  })
}

/**
 * A repository for `remote` to read origin from, git kept away from the developer's own
 * settings (a personal insteadOf would rewrite the URL), with the commands given run in it.
 * @param {{ after: (fn: () => void) => void }} t
 * @param {string[][]} commands
 */
function remoteRepo(t, commands) {
  const repo = tempDir(t)
  // An empty file, not the null device: git for Windows can't read the null device as a config file.
  const emptyConfig = join(tempDir(t), 'gitconfig')
  writeFileSync(emptyConfig, '')
  const saved = Object.fromEntries(Object.entries(process.env).filter(([x]) => x.startsWith('GIT_')))
  t.after(() => {
    for (const key of Object.keys(process.env).filter(x => x.startsWith('GIT_'))) {
      delete process.env[key]
    }
    Object.assign(process.env, saved)
  })
  for (const key of Object.keys(saved)) {
    delete process.env[key]
  }
  process.env.GIT_CONFIG_GLOBAL = emptyConfig
  process.env.GIT_CONFIG_NOSYSTEM = '1'
  for (const args of [['init', '-q'], ...commands]) {
    execFileSync('git', ['-C', repo, ...args.map(x => x.replace('<repo>', repo))], { stdio: 'ignore' })
  }
  return repo
}

const ORIGIN = 'https://dev.azure.com/org/Proj/_git/repo'
const ORIGIN_PARTS = JSON.stringify({ organization: 'https://dev.azure.com/org', project: 'Proj', repository: 'repo' })

test('run_remoteWithoutArgumentOrOrigin_refused', t => {
  // Arrange
  const EXIT_REFUSED = 1
  const c = captured('', { cwd: remoteRepo(t, []) })

  // Act
  const code = run(['remote'], c.io)

  // Assert
  assert.equal(code, EXIT_REFUSED)
  assert.ok(has(c.out, 'no origin remote'), c.all().join('\n'))
})

test('run_remoteWithNoGitThatStarts_badInput', t => {
  // Arrange
  const EXIT_BAD_INPUT = 3
  const c = captured('', { cwd: remoteRepo(t, [['remote', 'add', 'origin', ORIGIN]]) })
  const path = process.env.PATH
  t.after(() => { process.env.PATH = path })
  process.env.PATH = tempDir(t)

  // Act
  const code = run(['remote'], c.io)

  // Assert
  assert.equal(code, EXIT_BAD_INPUT, c.all().join('\n'))
  assert.ok(has(c.err, 'cannot run git, so origin is unknown'), c.all().join('\n'))
  assert.deepEqual(c.out, [])
})

// With no argument: origin as git uses it, then as configured (an insteadOf rewrites the first).
for (const [what, commands] of [
  ['origin', [['remote', 'add', 'origin', ORIGIN]]],
  ['rewrittenOrigin', [['remote', 'add', 'origin', ORIGIN], ['config', 'url.<repo>.insteadOf', ORIGIN]]],
]) {
  test(`run_remoteWithoutArgument_${what}_printsItsParts`, t => {
    // Arrange
    const EXIT_OK = 0
    const c = captured('', { cwd: remoteRepo(t, commands) })

    // Act
    const code = run(['remote'], c.io)

    // Assert
    assert.equal(code, EXIT_OK, c.all().join('\n'))
    assert.deepEqual(c.out, [ORIGIN_PARTS])
  })
}

for (const args of [['remote', 'a', 'b'], ['bogus']]) {
  test(`run_${args.join('_')}_exitsUsage`, () => {
    // Arrange
    const EXIT_USAGE = 2
    const c = captured()

    // Act
    const code = run(args, c.io)

    // Assert
    assert.equal(code, EXIT_USAGE)
  })
}

// --- pr ------------------------------------------------------------------------------------------

/**
 * A PR as `az repos pr show` prints it, with the fields given replaced.
 * @param {Record<string, unknown>} [fields]
 */
function prJson(fields = {}) {
  return JSON.stringify({
    status: 'active', isDraft: false, forkSource: null, autoCompleteSetBy: null,
    repository: { id: REPO_ID, name: 'repo', project: { id: PROJ_ID, name: 'My Project' } },
    targetRefName: 'refs/heads/main', sourceRefName: 'refs/heads/archive/x', mergeStatus: 'succeeded',
    lastMergeSourceCommit: { commitId: sha_a },
    lastMergeTargetCommit: { commitId: tgt_a }, reviewers: [],
    ...fields,
  })
}

/** @param {Record<string, unknown>} [fields] */
function prCheck(fields) {
  const c = captured(prJson(fields))
  const code = run(['pr', '--default', 'main', '--project', 'my project', '--repository', 'REPO'], c.io)
  return { code, ...c }
}

test('run_prGoodArchivePr_printsItsIds', () => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const { code, out, all } = prCheck()

  // Assert
  assert.equal(code, EXIT_OK, all().join('\n'))
  assert.deepEqual(out, [`head=${sha_a}`, `target=${tgt_a}`, 'source=refs/heads/archive/x', `repository_id=${REPO_ID}`, `project_id=${PROJ_ID}`, 'pr=ok'])
})

for (const [want, fields] of [
  ['from a fork', { forkSource: { repository: {} } }],
  ['not refs/heads/main', { targetRefName: 'refs/heads/release' }],
  ['(a conflict, or a failed merge)', { mergeStatus: 'conflicts' }],
  ['not active', { status: 'completed' }],
  ['is a draft', { isDraft: true }],
  ['auto-complete is set (by Ann)', { autoCompleteSetBy: { displayName: 'Ann' } }],
  ['belongs to Other/repo, not my project/REPO', { repository: { id: REPO_ID, name: 'repo', project: { id: PROJ_ID, name: 'Other' } } }],
  ['no last merge source commit', { lastMergeSourceCommit: { commitId: 'abc' } }],
  ['no last merge target commit', { lastMergeTargetCommit: null }],
  ['no last merge target commit', { lastMergeTargetCommit: { commitId: 'abc\narchive-pr: completed' } }],
  // A branch name git allows but a shell would expand is never passed on.
  ...['refs/heads/archive/$(id)', 'refs/heads/archive/`id`', 'refs/heads/a..b', 'refs/pull/1/head', 'refs/heads/-x']
    .map(x => ['named in safe characters', { sourceRefName: x }]),
]) {
  test(`run_pr_${Object.keys(fields).join('+')}_${want}_refused`, () => {
    // Arrange
    const EXIT_REFUSED = 1

    // Act
    const { code, out, all } = prCheck(/** @type {Record<string, unknown>} */ (fields))

    // Assert
    assert.equal(code, EXIT_REFUSED)
    assert.ok(has(all(), /** @type {string} */ (want)), all().join('\n'))
    assert.equal(out.at(-1), 'pr=refused')
  })
}

// A merge still being computed is a wait, not a refusal.
for (const mergeStatus of ['queued', 'notSet']) {
  test(`run_prMergeStatus_${mergeStatus}_isAWait`, () => {
    // Arrange
    const EXIT_WAIT = 4

    // Act
    const { code, out } = prCheck({ mergeStatus })

    // Assert
    assert.equal(code, EXIT_WAIT)
    assert.equal(out.at(-1), 'pr=wait')
  })
}

for (const args of [
  ['pr', '--default', 'main'],
  ['pr', '--default', 'main', '--project', 'p', '--repository', 'r', '--default', 'main'],
  // The default branch is held to the source branch's rule: no .., //, trailing / or .lock.
  ...['a..b', 'a//b', 'main/', 'main.lock'].map(x => ['pr', '--default', x, '--project', 'p', '--repository', 'r']),
]) {
  test(`run_${args.join('_')}_exitsUsage`, () => {
    // Arrange
    const EXIT_USAGE = 2
    const c = captured(prJson())

    // Act
    const code = run(args, c.io)

    // Assert
    assert.equal(code, EXIT_USAGE)
  })
}

// Untrusted text never forms a pipeline logging command: ##vso[, ##[ and :: are broken, as the
// other scripts break them.
test('run_prStatusWithLoggingCommands_showsThemBroken', () => {
  // Arrange
  const EXIT_REFUSED = 1

  // Act
  const { code, all } = prCheck({ status: '##vso[task.setvariable variable=x]1 ##VSO[x] ##[group]y ::error::z' })

  // Assert
  assert.equal(code, EXIT_REFUSED)
  assert.ok(!all().some(x => /##vso\[|##\[|::/i.test(x)), all().join('\n'))
  assert.ok(has(all(), 'the PR is #\\u0023vso[task.setvariable variable=x]1 #\\u0023VSO[x] #\\u0023[group]y :\\u003aerror:\\u003az, not active'), all().join('\n'))
})

// --- policies ------------------------------------------------------------------------------------

/**
 * A policy evaluation as az prints it.
 * @param {string} type
 * @param {string} status
 * @param {{ blocking?: boolean, settings?: unknown, context?: unknown }} [more]
 */
function pol(type, status, { blocking = true, settings = {}, context = { isExpired: false } } = {}) {
  return { configuration: { isBlocking: blocking, isEnabled: true, isDeleted: false, type: { id: type, displayName: type }, settings }, context, status }
}

/**
 * A "Require a merge strategy" configuration as `az repos policy list` prints it.
 * @param {unknown} settings
 * @param {boolean} [enabled]
 */
function mpol(settings, enabled = true) {
  return { id: 233, isEnabled: enabled, isBlocking: true, isDeleted: false, type: { id: MS, displayName: 'Require a merge strategy' }, settings }
}

/** @param {string} input @param {string[]} [more] */
function policies(input, more = []) {
  const c = captured(input)
  const code = run(['policies', ...more], c.io)
  return { code, state: c.out.at(-1), ...c }
}

for (const [what, input, want] of [
  ['approved', [pol(MR, 'approved'), pol(BUILD, 'approved')], 'approved'],
  // An unmet Minimum reviewers reads queued (no votes yet) or rejected (a vote against). Only
  // queued is the reviewer count alone: rejected, or any other status, blocks, so it is never
  // the state a bypass can apply to.
  ['reviewers only, queued', [pol(MR, 'queued'), pol(BUILD, 'approved'), pol('other', 'rejected', { blocking: false })], 'reviewers'],
  ['a rejected reviewer policy', [pol(MR, 'rejected'), pol(BUILD, 'approved')], 'blocked'],
  ['a broken reviewer policy', [pol(MR, 'broken')], 'blocked'],
  // A build not yet run may carry no context.
  ['a queued build without a context', [pol(BUILD, 'queued', { context: null })], 'pending'],
  ['a running build', [pol(MR, 'queued'), pol(BUILD, 'running')], 'pending'],
  ['a queued build', [pol(BUILD, 'queued')], 'pending'],
  ['a failed build', [pol(MR, 'approved'), pol(BUILD, 'rejected')], 'blocked'],
  // Waiting changes nothing for any policy but a build.
  // A Required reviewers policy still waiting is met by an approval: not blocked, and never
  // the bypassable reviewer count. Rejected, or next to anything blocked, it blocks.
  ['a queued Required reviewers policy', [pol(RR, 'queued')], 'approval'],
  ['Required reviewers and the reviewer count, queued', [pol(RR, 'queued'), pol(MR, 'queued'), pol(BUILD, 'approved')], 'approval'],
  ['a rejected Required reviewers policy', [pol(RR, 'rejected')], 'blocked'],
  ['Required reviewers queued next to a failed build', [pol(RR, 'queued'), pol(BUILD, 'rejected')], 'blocked'],
  ['Required reviewers queued next to a running build', [pol(RR, 'queued'), pol(BUILD, 'running')], 'pending'],
  ['a running status policy', [pol(STATUS_POLICY, 'running')], 'blocked'],
  ['an expired build', [pol(BUILD, 'approved', { context: { isExpired: true } })], 'blocked'],
  ['the REST shape', { value: [pol(BUILD, 'notApplicable')] }, 'approved'],
  ['no evaluations', [], 'none'],
]) {
  test(`run_policies_${what}_is_${want}`, () => {
    // Arrange
    const EXIT_OK = 0
    const EXIT_NOT_MET = 1
    const wantCode = want === 'approved' || want === 'none' ? EXIT_OK : EXIT_NOT_MET

    // Act
    const { code, state, all } = policies(JSON.stringify(input))

    // Assert
    assert.equal(state, `policies=${want}`, all().join('\n'))
    assert.equal(code, wantCode)
  })
}

// A build's expiry is read strictly: an approved build that doesn't say whether it expired is
// bad input, never approved.
test('run_policiesApprovedBuildWithoutIsExpired_exitsBadInput', () => {
  // Arrange
  const EXIT_BAD_INPUT = 3

  // Act
  const { code, all } = policies(JSON.stringify([pol(BUILD, 'approved', { context: null })]))

  // Assert
  assert.equal(code, EXIT_BAD_INPUT)
  assert.ok(has(all(), 'no boolean context.isExpired'), all().join('\n'))
})

test('run_policiesNotJson_exitsBadInput', () => {
  // Arrange
  const EXIT_BAD_INPUT = 3

  // Act
  const { code } = policies('not json')

  // Assert
  assert.equal(code, EXIT_BAD_INPUT)
})

// A missing isBlocking never reads as non-blocking; nor one that only looks like a boolean, or null.
for (const blocking of [undefined, 'true', 'false', 0, null]) {
  test(`run_policiesIsBlocking_${JSON.stringify(blocking) ?? 'missing'}_exitsBadInput`, () => {
    // Arrange
    const EXIT_BAD_INPUT = 3
    const configuration = { isEnabled: true, type: { id: BUILD }, ...(blocking === undefined ? {} : { isBlocking: blocking }) }

    // Act
    const { code, all } = policies(JSON.stringify([{ configuration, status: 'rejected' }]))

    // Assert
    assert.equal(code, EXIT_BAD_INPUT)
    assert.ok(has(all(), 'no boolean configuration.isBlocking'), all().join('\n'))
  })
}

// A list as long as the page az was asked for may be cut short.
test('run_policiesFullPage_exitsBadInput', () => {
  // Arrange
  const EXIT_BAD_INPUT = 3
  const PAGE_SIZE = '2'

  // Act
  const { code, all } = policies(JSON.stringify([pol(BUILD, 'approved'), pol(MR, 'approved')]), ['--page-size', PAGE_SIZE])

  // Assert
  assert.equal(code, EXIT_BAD_INPUT)
  assert.ok(has(all(), 'too many to read as one complete list'), all().join('\n'))
})

test('run_policiesFileWithByteOrderMark_reads', t => {
  // Arrange
  const EXIT_OK = 0
  const PAGE_SIZE = '3'
  const file = join(tempDir(t), 'pol-bom')
  writeFileSync(file, '\uFEFF' + JSON.stringify([pol(BUILD, 'approved'), pol(MR, 'approved')]))
  const c = captured()

  // Act
  const code = run(['policies', '--page-size', PAGE_SIZE, file], c.io)

  // Assert
  assert.equal(code, EXIT_OK, c.all().join('\n'))
  assert.equal(c.out.at(-1), 'policies=approved')
})

// --- complete-body -------------------------------------------------------------------------------

/**
 * A PR as the PATCH reads it: its head, reviewers and target.
 * @param {string} head
 * @param {unknown[]} [reviewers]
 * @param {string} [target]
 */
function prVotes(head, reviewers = [], target = tgt_a, source = 'refs/heads/archive/x') {
  return { status: 'active', sourceRefName: source, lastMergeSourceCommit: { commitId: head }, lastMergeTargetCommit: { commitId: target }, reviewers }
}

/**
 * complete-body with the policies on standard input, the PR and the branch's merge policies in
 * files, and the settings in the checkout's package.json.
 * @param {{ after: (fn: () => void) => void }} t
 * @param {{ settings?: unknown | null, policies: unknown, pr: unknown, mergePolicies?: unknown, more?: string[] }} options
 */
function completeBody(t, { settings = { host: 'azure-devops' }, policies, pr, mergePolicies = [], more = [] }) {
  const root = rootWith(t, settings ?? undefined)
  const prFile = join(root, 'cb-pr.json')
  const mpFile = join(root, 'cb-mp.json')
  writeFileSync(prFile, typeof pr === 'string' ? pr : JSON.stringify(pr))
  writeFileSync(mpFile, JSON.stringify(mergePolicies))
  const c = captured(JSON.stringify(policies), { root })
  const code = run(['complete-body', '--commit', sha_a, '--target', tgt_a, '--pr', prFile, '--policies', '-', '--merge-policies', mpFile, ...more], c.io)
  return { code, ...c, body: () => JSON.parse(c.out.join('\n')) }
}

test('run_completeBody_approvedPolicies_completesPinnedWithDefaults', t => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const r = completeBody(t, { policies: [pol(MR, 'approved')], pr: prVotes(sha_a), more: ['--message', 'Archive x'] })

  // Assert
  assert.equal(r.code, EXIT_OK, r.all().join('\n'))
  const b = r.body()
  assert.equal(b.status, 'completed')
  assert.equal(b.lastMergeSourceCommit.commitId, sha_a)
  assert.equal(b.completionOptions.bypassPolicy, undefined)
  assert.equal(b.completionOptions.mergeCommitMessage, 'Archive x')
  assert.equal(b.completionOptions.mergeStrategy, 'squash')
  assert.equal(b.completionOptions.deleteSourceBranch, true)
  assert.equal(b.completionOptions.transitionWorkItems, false)
})

test('run_completeBody_sourceNotAnArchiveBranch_keepsTheBranch', t => {
  // Arrange
  const EXIT_OK = 0
  const sources = ['refs/heads/release/long-lived', 'refs/heads/archive/', 'refs/heads/archived/x', null]

  for (const source of sources) {
    // Act
    const r = completeBody(t, { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [], tgt_a, source) })

    // Assert
    assert.equal(r.code, EXIT_OK, r.all().join('\n'))
    assert.equal(r.body().completionOptions.deleteSourceBranch, false, String(source))
  }
})

test('run_completeBody_branchWithoutPolicies_completesWithoutBypassOrMessage', t => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const r = completeBody(t, { policies: [], pr: prVotes(sha_a) })

  // Assert
  assert.equal(r.code, EXIT_OK, r.all().join('\n'))
  assert.equal(r.body().completionOptions.bypassPolicy, undefined)
  assert.equal(r.body().completionOptions.mergeCommitMessage, undefined)
})

for (const [what, options, want] of [
  ['a moved head', { policies: [pol(MR, 'approved')], pr: prVotes(sha_b) }, `head is no longer ${sha_a}`],
  // The target too: a PR whose merge Azure DevOps computed against another commit of the
  // default branch than the verified one never completes.
  ['a moved target', { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [], sha_b) }, `merge was computed against ${sha_b}, not ${tgt_a}`],
  ['no target commit', { policies: [pol(MR, 'approved')], pr: { status: 'active', lastMergeSourceCommit: { commitId: sha_a } } }, `merge was computed against nothing, not ${tgt_a}`],
  // A vote against, or a required reviewer who hasn't approved, refuses in every policy state.
  ['a Reject vote', { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [{ displayName: 'Ann', vote: -10 }]) }, 'Ann voted Reject'],
  ['a Waiting-for-author vote with no policies', { policies: [], pr: prVotes(sha_a, [{ displayName: 'Bo', vote: -5 }]) }, 'Bo voted Waiting for author'],
  ['an unapproved required reviewer', { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [{ displayName: 'Cy', vote: 0, isRequired: true }]) }, "Cy is a required reviewer and hasn't approved"],
  ['reviewers without --bypass-reviewers', { policies: [pol(MR, 'queued')], pr: prVotes(sha_a) }, 'needs a review'],
  ['a bypass without the setting', { policies: [pol(MR, 'queued')], pr: prVotes(sha_a), more: ['--bypass-reviewers'] }, 'archiveBypassReviewers is not true'],
  ['blocked policies', { policies: [pol(MR, 'queued'), pol(BUILD, 'rejected')], pr: prVotes(sha_a), more: ['--bypass-reviewers'] }, 'policies are blocked'],
  ['pending policies', { policies: [pol(BUILD, 'running')], pr: prVotes(sha_a) }, 'policies are pending'],
  // A vote against still refuses, naming the reviewer, when another reviewer's entry is bad
  // input, in either order.
  ['a Reject before bad input', { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [{ displayName: 'Ann', vote: -10 }, { displayName: 'Bo', vote: 1 }]) }, 'Ann voted Reject'],
  ['a Reject after bad input', { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [{ displayName: 'Bo', vote: 'x' }, { displayName: 'Ann', vote: -10 }]) }, 'Ann voted Reject'],
  ['autoMerge false', { settings: { host: 'azure-devops', autoMerge: false }, policies: [pol(MR, 'approved')], pr: prVotes(sha_a) }, 'autoMerge is false'],
  ['a GitHub repository', { settings: null, policies: [pol(MR, 'approved')], pr: prVotes(sha_a) }, 'not on Azure DevOps'],
]) {
  test(`run_completeBody_${what}_refused`, t => {
    // Arrange
    const EXIT_REFUSED = 1

    // Act
    const r = completeBody(t, /** @type {any} */ (options))

    // Assert
    assert.equal(r.code, EXIT_REFUSED, r.all().join('\n'))
    assert.ok(has(r.all(), /** @type {string} */ (want)), r.all().join('\n'))
  })
}

test('run_completeBody_targetIdWithLineBreak_forgesNoLine', t => {
  // Arrange
  const EXIT_REFUSED = 1
  const pr = { status: 'active', lastMergeSourceCommit: { commitId: sha_a }, lastMergeTargetCommit: { commitId: 'x\n- forged' } }

  // Act
  const r = completeBody(t, { policies: [pol(MR, 'approved')], pr })

  // Assert
  assert.equal(r.code, EXIT_REFUSED)
  const ONE_PROBLEM = 1
  assert.equal(r.all().filter(x => x.startsWith('- ')).length, ONE_PROBLEM, r.all().join('\n'))
})

test('run_completeBody_approvingRequiredReviewer_completes', t => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const r = completeBody(t, { policies: [pol(MR, 'approved')], pr: prVotes(sha_a, [{ displayName: 'Cy', vote: 10, isRequired: true }, { displayName: 'Di', vote: 0, isRequired: null }]) })

  // Assert
  assert.equal(r.code, EXIT_OK, r.all().join('\n'))
})

// Reviewers are read strictly: no reviewers list, a vote that isn't a number, a vote Azure DevOps
// never sends (never a required reviewer's approval), or an isRequired that isn't a boolean
// (never read as false) is bad input, never "no objection".
for (const [what, pr, want] of [
  ['no reviewers list', { status: 'active', lastMergeSourceCommit: { commitId: sha_a }, lastMergeTargetCommit: { commitId: tgt_a } }, 'reviewers must be an array'],
  ...[{ displayName: 'Ann' }, { displayName: 'Ann', vote: '-10' }, { displayName: 'Ann', vote: null }]
    .map(x => [`vote ${JSON.stringify(x.vote)}`, prVotes(sha_a, [x]), "a reviewer's vote must be a number"]),
  ...[{ displayName: 'Ann', vote: 1, isRequired: true }, { displayName: 'Ann', vote: 0.5, isRequired: true },
    { displayName: 'Ann', vote: 1e308, isRequired: true }, { displayName: 'Ann', vote: -1 }, { displayName: 'Ann', vote: 11 }]
    .map(x => [`vote ${x.vote}`, prVotes(sha_a, [x]), "a reviewer's vote must be 10, 5, 0, -5 or -10"]),
  ...['true', 1, {}].map(x => [`isRequired ${JSON.stringify(x)}`, prVotes(sha_a, [{ displayName: 'Cy', vote: 0, isRequired: x }]), 'isRequired must be a boolean']),
]) {
  test(`run_completeBody_${what}_exitsBadInput`, t => {
    // Arrange
    const EXIT_BAD_INPUT = 3

    // Act
    const r = completeBody(t, { policies: [pol(MR, 'approved')], pr })

    // Assert
    assert.equal(r.code, EXIT_BAD_INPUT, r.all().join('\n'))
    assert.ok(has(r.all(), /** @type {string} */ (want)), r.all().join('\n'))
  })
}

const BYPASS = { host: 'azure-devops', archiveBypassReviewers: true }

test('run_completeBody_allowedBypass_bypassesPinnedWithAReason', t => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const r = completeBody(t, { settings: BYPASS, policies: [pol(MR, 'queued'), pol(BUILD, 'approved')], pr: prVotes(sha_a, [{ displayName: 'Ann', vote: 0 }, { displayName: 'Bo', vote: 5 }]), more: ['--bypass-reviewers'] })

  // Assert
  assert.equal(r.code, EXIT_OK, r.all().join('\n'))
  const b = r.body()
  assert.equal(b.completionOptions.bypassPolicy, true)
  assert.equal(b.lastMergeSourceCommit.commitId, sha_a)
  assert.ok(b.completionOptions.bypassReason.includes(sha_a))
})

for (const [what, policies, pr, want] of [
  // A min-reviewer policy rejected by an explicit vote must not allow a bypass.
  ['a Reject vote', [pol(MR, 'rejected'), pol(BUILD, 'approved')], prVotes(sha_a, [{ displayName: 'Ann', vote: -10 }]), 'Ann voted Reject'],
  ['a Waiting-for-author vote', [pol(MR, 'rejected')], prVotes(sha_a, [{ displayName: 'Bo', vote: -5 }]), 'Bo voted Waiting for author'],
  // Nor past the target pin.
  ['a moved target', [pol(MR, 'queued'), pol(BUILD, 'approved')], prVotes(sha_a, [], sha_b), `merge was computed against ${sha_b}`],
  ['an unapproved required reviewer', [pol(MR, 'queued')], prVotes(sha_a, [{ displayName: 'Cy', vote: 0, isRequired: true }]), 'required reviewer'],
  // Nor past a Required reviewers policy still waiting for its group's approval.
  ['a Required reviewers policy', [pol(RR, 'queued'), pol(MR, 'queued')], prVotes(sha_a), 'needs an approval from the reviewers it names'],
]) {
  test(`run_completeBody_bypassPast_${what}_refused`, t => {
    // Arrange
    const EXIT_REFUSED = 1

    // Act
    const r = completeBody(t, { settings: BYPASS, policies, pr, more: ['--bypass-reviewers'] })

    // Assert
    assert.equal(r.code, EXIT_REFUSED, r.all().join('\n'))
    assert.ok(has(r.all(), /** @type {string} */ (want)), r.all().join('\n'))
  })
}

// --bypass-reviewers never adds a bypass that isn't needed.
test('run_completeBody_bypassReviewersWithApprovedPolicies_addsNoBypass', t => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const r = completeBody(t, { settings: BYPASS, policies: [pol(MR, 'approved')], pr: prVotes(sha_a), more: ['--bypass-reviewers'] })

  // Assert
  assert.equal(r.code, EXIT_OK, r.all().join('\n'))
  assert.equal(r.body().completionOptions.bypassPolicy, undefined)
})

// The merge strategy: from the branch's policy configurations, the first that every "Require a
// merge strategy" policy allows, squash first; named even under a bypass.
for (const [what, mergePolicies, policies, more, want] of [
  ['no merge policy', [], [], [], 'squash'],
  // As Azure DevOps returns it: only the allowed strategy is listed.
  ['a no-fast-forward-only policy', [mpol({ allowNoFastForward: true, scope: [{ refName: 'refs/heads/main', matchKind: 'Exact' }] })], [], [], 'noFastForward'],
  ['a squash-or-rebase policy', [mpol({ allowRebase: true, allowSquash: true })], [], [], 'squash'],
  ['a semi-linear policy', [mpol({ allowRebaseMerge: true })], [], [], 'rebaseMerge'],
  ["the policy's older squash-only form", [mpol({ useSquashMerge: true })], [], [], 'squash'],
  ['a policy naming none', [mpol({})], [], [], 'noFastForward'],
  ["two policies' common strategy", [mpol({ allowSquash: true, allowRebase: true }), mpol({ allowRebase: true })], [], [], 'rebase'],
  ['a disabled merge policy', [mpol({ allowNoFastForward: true }, false)], [], [], 'squash'],
  // Evaluations carry their configuration: those read as configurations too.
  ['a merge policy read from an evaluation', [], [pol(MS, 'approved', { settings: { allowRebase: true } })], [], 'rebase'],
  // A bypass under a restrictive policy still names the allowed strategy.
  ['a bypass under a restrictive policy', [mpol({ allowRebase: true })], [pol(MR, 'queued')], ['--bypass-reviewers'], 'rebase'],
  // The PR's own evaluations name every policy that applies to it, inherited or prefix-scoped
  // ones too: a merge policy there counts even when the branch's list misses it.
  ["a merge policy only in the PR's evaluations", [], [pol(MR, 'approved'), pol(MS, 'approved', { settings: { allowRebase: true } })], [], 'rebase'],
]) {
  test(`run_completeBody_mergeStrategy_${what}_is_${want}`, t => {
    // Arrange
    const EXIT_OK = 0

    // Act
    const r = completeBody(t, { settings: BYPASS, policies, pr: prVotes(sha_a), mergePolicies, more })

    // Assert
    assert.equal(r.code, EXIT_OK, r.all().join('\n'))
    assert.equal(r.body().completionOptions.mergeStrategy, want)
  })
}

test('run_completeBody_disjointMergePolicies_refused', t => {
  // Arrange
  const EXIT_REFUSED = 1

  // Act
  const r = completeBody(t, { settings: BYPASS, policies: [pol(MR, 'approved')], pr: prVotes(sha_a), mergePolicies: [mpol({ allowSquash: true }), mpol({ allowRebase: true })] })

  // Assert
  assert.equal(r.code, EXIT_REFUSED)
  assert.ok(has(r.all(), 'no merge type in common'), r.all().join('\n'))
})

// A merge policy whose settings can't be read is bad input, never "anything goes".
test('run_completeBody_mergePolicyWithoutSettings_exitsBadInput', t => {
  // Arrange
  const EXIT_BAD_INPUT = 3

  // Act
  const r = completeBody(t, { settings: BYPASS, policies: [pol(MR, 'approved')], pr: prVotes(sha_a), mergePolicies: [mpol(null)] })

  // Assert
  assert.equal(r.code, EXIT_BAD_INPUT)
  assert.ok(has(r.all(), 'merge-strategy policy has no settings'), r.all().join('\n'))
})

/**
 * complete-body's own arguments, with the files they name in place.
 * @param {{ after: (fn: () => void) => void }} t
 */
function completeBodyFiles(t) {
  const root = rootWith(t, { host: 'azure-devops' })
  const files = { pol: join(root, 'pol-ok'), pr: join(root, 'pr-ok'), mp: join(root, 'mp-ok') }
  writeFileSync(files.pol, JSON.stringify([pol(MR, 'approved')]))
  writeFileSync(files.pr, JSON.stringify(prVotes(sha_a)))
  writeFileSync(files.mp, '[]')
  return { root, ...files }
}

for (const [what, flag] of [['a short target id', '--target'], ['a short commit id', '--commit']]) {
  test(`run_completeBody_${what}_exitsBadInputNamingIt`, t => {
    // Arrange
    const EXIT_BAD_INPUT = 3
    const f = completeBodyFiles(t)
    const ids = { '--commit': sha_a, '--target': tgt_a, [flag]: 'abc' }
    const c = captured('', { root: f.root })

    // Act
    const code = run(['complete-body', '--commit', ids['--commit'], '--target', ids['--target'], '--pr', f.pr, '--policies', f.pol, '--merge-policies', f.mp], c.io)

    // Assert
    assert.equal(code, EXIT_BAD_INPUT)
    assert.ok(has(c.all(), `${flag} must be a full 40-character commit id`), c.all().join('\n'))
  })
}

test('run_completeBody_AMessageThatStartsWithDashes_IsTheMessage', t => {
  // Arrange
  const message = '--archive c-one'

  // Act
  const r = completeBody(t, { policies: [pol(MR, 'approved')], pr: prVotes(sha_a), more: ['--message', message] })

  // Assert
  const { completionOptions } = JSON.parse(r.all().join('\n'))
  assert.equal(completionOptions.mergeCommitMessage, message)
  assert.equal(completionOptions.bypassPolicy, undefined)
})

for (const [what, args] of [
  ['no --target', x => ['--commit', sha_a, '--pr', x.pr, '--policies', x.pol, '--merge-policies', x.mp]],
  ['--target twice', x => ['--commit', sha_a, '--target', tgt_a, '--target', tgt_a, '--pr', x.pr, '--policies', x.pol, '--merge-policies', x.mp]],
  ['--commit twice', x => ['--commit', sha_a, '--target', tgt_a, '--commit', sha_a, '--pr', x.pr, '--policies', x.pol, '--merge-policies', x.mp]],
  ['a flag as --target', x => ['--commit', sha_a, '--target', '--bypass-reviewers', '--pr', x.pr, '--policies', x.pol, '--merge-policies', x.mp]],
  ['--bypass-reviewers as --message', x => ['--commit', sha_a, '--target', tgt_a, '--pr', x.pr, '--policies', x.pol, '--merge-policies', x.mp, '--message', '--bypass-reviewers']],
  ['--message without one', x => ['--commit', sha_a, '--target', tgt_a, '--pr', x.pr, '--policies', x.pol, '--merge-policies', x.mp, '--message']],
  ['no --merge-policies', x => ['--commit', sha_a, '--target', tgt_a, '--pr', x.pr, '--policies', x.pol]],
  ['two from standard input', x => ['--commit', sha_a, '--target', tgt_a, '--pr', '-', '--policies', '-', '--merge-policies', x.mp]],
]) {
  test(`run_completeBody_${what}_exitsUsage`, t => {
    // Arrange
    const EXIT_USAGE = 2
    const f = completeBodyFiles(t)
    const c = captured('', { root: f.root })

    // Act
    const code = run(['complete-body', ...(/** @type {(f: any) => string[]} */ (args))(f)], c.io)

    // Assert
    assert.equal(code, EXIT_USAGE)
  })
}

// --- installed -----------------------------------------------------------------------------------

/** A lock entry: "node_modules/<name>": { version, resolved, integrity, dev }. */
function lockEntry(/** @type {string} */ name, /** @type {string} */ version, /** @type {string} */ integrity) {
  return { [`node_modules/${name}`]: { version, resolved: `https://registry.npmjs.org/${name}/-/x-${version}.tgz`, integrity, dev: true } }
}

const OS_GOOD = lockEntry('@fission-ai/openspec', '1.14.1', 'sha512-good')
const DEP_GOOD = lockEntry('dep', '1.0.0', 'sha512-dep')

/**
 * A directory as npm leaves it: a package-lock.json, its record of the install
 * (node_modules/.package-lock.json), and OpenSpec's own package.json.
 * @param {{ after: (fn: () => void) => void }} t
 */
function install(t) {
  const dir = tempDir(t)
  mkdirSync(join(dir, 'node_modules', '@fission-ai', 'openspec'), { recursive: true })
  return {
    dir,
    /** package-lock.json as npm writes it, with the entries given. */
    lock: (/** @type {object} */ entries) => writeFileSync(join(dir, 'package-lock.json'), JSON.stringify({ name: 'x', lockfileVersion: 3, requires: true, packages: { '': { devDependencies: { '@fission-ai/openspec': '1.14.1' } }, ...entries } })),
    /** npm's record of an install, and the installed OpenSpec's version. */
    stamp: (/** @type {object} */ entries, /** @type {string} */ version) => {
      writeFileSync(join(dir, 'node_modules', '.package-lock.json'), JSON.stringify({ name: 'x', lockfileVersion: 3, requires: true, packages: entries }))
      writeFileSync(join(dir, 'node_modules', '@fission-ai', 'openspec', 'package.json'), JSON.stringify({ name: '@fission-ai/openspec', version }))
    },
    /** @param {string[]} [more] */
    check: (more = []) => {
      const c = captured()
      const code = run(['installed', ...more, dir], c.io)
      return { code, ...c }
    },
  }
}

/**
 * The verdict wanted: ok when no problem is given, else a mismatch naming it.
 * @param {{ code: number, out: string[], all: () => string[] }} r
 * @param {string} [problem]
 */
function assertInstalled(r, problem) {
  const EXIT_OK = 0
  const EXIT_MISMATCH = 1
  if (problem === undefined) {
    assert.equal(r.code, EXIT_OK, r.all().join('\n'))
    assert.deepEqual(r.all(), ['installed=ok'])
  } else {
    assert.equal(r.code, EXIT_MISMATCH, r.all().join('\n'))
    assert.equal(r.out.at(-1), 'installed=mismatch')
    assert.ok(r.out.includes(`- ${problem}`), r.all().join('\n'))
  }
}

test('run_installed_recordMatchesLock_isOk', t => {
  // Arrange
  const i = install(t)
  i.lock({ ...OS_GOOD, ...DEP_GOOD })
  i.stamp({ ...OS_GOOD, ...DEP_GOOD }, '1.14.1')

  // Act
  const r = i.check()

  // Assert
  assertInstalled(r)
})

test('run_installed_noDirectory_readsTheCurrentOne', t => {
  // Arrange
  const EXIT_OK = 0
  const i = install(t)
  i.lock({ ...OS_GOOD, ...DEP_GOOD })
  i.stamp({ ...OS_GOOD, ...DEP_GOOD }, '1.14.1')
  const c = captured('', { cwd: i.dir })

  // Act
  const code = run(['installed'], c.io)

  // Assert
  assert.equal(code, EXIT_OK, c.all().join('\n'))
  assert.deepEqual(c.all(), ['installed=ok'])
})

for (const [what, lock, record, version, problem] of [
  ['a pinned package missing', { ...OS_GOOD, ...DEP_GOOD }, OS_GOOD, '1.14.1', "dep: the lock pins it, but it isn't installed"],
  ['an extra package', { ...OS_GOOD, ...DEP_GOOD }, { ...OS_GOOD, ...DEP_GOOD, ...lockEntry('extra', '1.0.0', 'sha512-x') }, '1.14.1', "extra: installed, but package-lock.json doesn't name it"],
  ['another version', { ...OS_GOOD, ...DEP_GOOD }, { ...OS_GOOD, ...lockEntry('dep', '9.9.9', 'sha512-dep') }, '1.14.1', 'dep: installed version 9.9.9, the lock pins 1.0.0'],
  ["OpenSpec's package.json another version", { ...OS_GOOD, ...DEP_GOOD }, { ...OS_GOOD, ...DEP_GOOD }, '1.15.0', "@fission-ai/openspec's package.json says 1.15.0, the lock pins 1.14.1"],
  // Optional and peer packages the lock pins may be left out (another platform's binaries).
  ['optional and peer packages left out', { ...OS_GOOD, ...DEP_GOOD, 'node_modules/fsevents': { version: '2.0.0', optional: true }, 'node_modules/p': { version: '1.0.0', peer: true } }, { ...OS_GOOD, ...DEP_GOOD }, '1.14.1', undefined],
  // The same tarball from another registry URL (a mirror) is the same package; another
  // integrity isn't. Where the lock pins no integrity, the URL is what identifies it.
  ['a mirror URL with the same integrity', { ...OS_GOOD, ...DEP_GOOD }, { ...OS_GOOD, 'node_modules/dep': { version: '1.0.0', resolved: 'https://feed.example/dep-1.0.0.tgz', integrity: 'sha512-dep' } }, '1.14.1', undefined],
  ['a mirror URL where the lock pins no integrity', { ...OS_GOOD, 'node_modules/dep': { version: '1.0.0', resolved: 'https://registry.npmjs.org/dep/-/x-1.0.0.tgz' } }, { ...OS_GOOD, 'node_modules/dep': { version: '1.0.0', resolved: 'https://feed.example/dep-1.0.0.tgz', integrity: 'sha512-dep' } }, '1.14.1', 'dep: installed resolved https://feed.example/dep-1.0.0.tgz, the lock pins https://registry.npmjs.org/dep/-/x-1.0.0.tgz'],
  ['a link', { ...OS_GOOD, ...DEP_GOOD }, { ...OS_GOOD, 'node_modules/dep': { version: '1.0.0', integrity: 'sha512-dep', link: true } }, '1.14.1', 'dep: installed link true, the lock pins none'],
  ['a lock without OpenSpec', { 'node_modules/dep': { version: '1.0.0', integrity: 'sha512-dep' } }, { 'node_modules/dep': { version: '1.0.0', integrity: 'sha512-dep' } }, '1.14.1', 'package-lock.json pins no @fission-ai/openspec'],
  // An inherited property is never a pin.
  ['__proto__ in the record', { ...OS_GOOD, ...DEP_GOOD }, JSON.parse(JSON.stringify({ ...OS_GOOD, ...DEP_GOOD }).slice(0, -1) + ',"__proto__":{"version":"1.0.0"}}'), '1.14.1', "__proto__: installed, but package-lock.json doesn't name it"],
]) {
  test(`run_installed_${what}_${problem === undefined ? 'isOk' : 'isAMismatch'}`, t => {
    // Arrange
    const i = install(t)
    i.lock(lock)
    i.stamp(record, version)

    // Act
    const r = i.check()

    // Assert
    assertInstalled(r, problem)
  })
}

test('run_installed_noOpenSpecPackageJson_isAMismatch', t => {
  // Arrange
  const i = install(t)
  i.lock({ ...OS_GOOD, ...DEP_GOOD })
  i.stamp({ ...OS_GOOD, ...DEP_GOOD }, '1.14.1')
  rmSync(join(i.dir, 'node_modules', '@fission-ai', 'openspec', 'package.json'))

  // Act
  const r = i.check()

  // Assert
  assertInstalled(r, "@fission-ai/openspec's package.json says none, the lock pins 1.14.1")
})

// Untrusted text from the record stays on one line.
test('run_installed_versionWithLineBreak_forgesNoLine', t => {
  // Arrange
  const i = install(t)
  i.lock({ ...OS_GOOD, ...DEP_GOOD })
  i.stamp({ ...OS_GOOD, ...lockEntry('dep', '1.0.0\ninstalled=ok', 'sha512-dep') }, '1.14.1')

  // Act
  const r = i.check()

  // Assert
  const ONE_VERDICT = 1
  assert.equal(r.out.filter(x => x.startsWith('installed=')).length, ONE_VERDICT, r.all().join('\n'))
})

// --lock reads another file; a missing lock or record is a mismatch, a lock without packages
// bad input.
test('run_installed_noLockFile_isAMismatchUnlessLockGiven', t => {
  // Arrange
  const i = install(t)
  i.lock({ ...OS_GOOD, ...DEP_GOOD })
  i.stamp({ ...OS_GOOD, ...DEP_GOOD }, '1.14.1')
  const other = join(tempDir(t), 'other-lock.json')
  renameSync(join(i.dir, 'package-lock.json'), other)

  // Act
  const without = i.check()
  const withLock = i.check(['--lock', other])

  // Assert
  assertInstalled(without, `there is no lock file (${join(i.dir, 'package-lock.json')})`)
  assertInstalled(withLock)
})

test('run_installed_noRecord_isAMismatch', t => {
  // Arrange
  const i = install(t)
  i.lock({ ...OS_GOOD, ...DEP_GOOD })
  i.stamp({ ...OS_GOOD, ...DEP_GOOD }, '1.14.1')
  rmSync(join(i.dir, 'node_modules', '.package-lock.json'))

  // Act
  const r = i.check()

  // Assert
  assertInstalled(r, 'node_modules has no record of an npm install (node_modules/.package-lock.json)')
})

test('run_installed_lockfileVersion1_exitsBadInputSayingWhy', t => {
  // Arrange
  const EXIT_BAD_INPUT = 3
  const i = install(t)
  i.stamp({ ...OS_GOOD, ...DEP_GOOD }, '1.14.1')
  const v1 = join(tempDir(t), 'v1-lock.json')
  writeFileSync(v1, JSON.stringify({ lockfileVersion: 1, dependencies: {} }))

  // Act
  const r = i.check(['--lock', v1])

  // Assert
  assert.equal(r.code, EXIT_BAD_INPUT)
  assert.ok(has(r.all(), 'has no packages object (lockfileVersion 2 or later)'), r.all().join('\n'))
})

for (const args of [['installed', 'a', 'b'], ['installed', '--x'], ['installed', '--lock']]) {
  test(`run_${args.join('_')}_exitsUsage`, () => {
    // Arrange
    const EXIT_USAGE = 2
    const c = captured()

    // Act
    const code = run(args, c.io)

    // Assert
    assert.equal(code, EXIT_USAGE)
  })
}

// --- find-archive --------------------------------------------------------------------------------

/**
 * find-archive with the list on standard input and the arguments given.
 * @param {unknown} list
 * @param {string[]} [more]
 */
function findArchive(list, more = []) {
  const c = captured(JSON.stringify(list))
  const code = run(['find-archive', ...more], c.io)
  return { code, ...c }
}

test('run_findArchive_archiveBranches_printsTheirIdsNeverAForkOrATitleAlone', () => {
  // Arrange
  const EXIT_OK = 0
  const list = [
    { pullRequestId: 3, sourceRefName: 'refs/heads/archive/a', title: 'x' },
    { pullRequestId: 4, sourceRefName: 'refs/heads/archive/b', forkSource: { repository: {} } },
    { pullRequestId: 5, sourceRefName: 'refs/heads/other', title: 'Archive c' },
    { pullRequestId: 6, sourceRefName: 'refs/heads/other', title: 'Not an archive' },
  ]

  // Act
  const { code, out } = findArchive(list)

  // Assert
  assert.equal(code, EXIT_OK)
  assert.deepEqual(out, ['pr=3'])
})

test('run_findArchive_noArchivePr_printsNone', () => {
  // Arrange
  const EXIT_OK = 0

  // Act
  const { code, out } = findArchive([{ pullRequestId: 6, sourceRefName: 'refs/heads/other', title: 'x' }])

  // Assert
  assert.equal(code, EXIT_OK)
  assert.deepEqual(out, ['pr=none'])
})

test('run_findArchive_notAList_exitsBadInput', () => {
  // Arrange
  const EXIT_BAD_INPUT = 3

  // Act
  const { code, all } = findArchive({ pullRequestId: 3 })

  // Assert
  assert.equal(code, EXIT_BAD_INPUT)
  assert.ok(has(all(), 'must be a JSON array'), all().join('\n'))
})

test('run_findArchive_fullPage_exitsBadInput', () => {
  // Arrange
  const EXIT_BAD_INPUT = 3
  const PAGE_SIZE = '1'

  // Act
  const { code, all } = findArchive([{ pullRequestId: 3, sourceRefName: 'refs/heads/archive/a' }], ['--page-size', PAGE_SIZE])

  // Assert
  assert.equal(code, EXIT_BAD_INPUT)
  assert.ok(has(all(), 'too many to read as one complete list'), all().join('\n'))
})

// Azure DevOps may cap a page below the --top asked for: the list past it must be empty.
for (const [what, past, cutShort, wantText] of [
  ['an empty list past the page', [], false, 'pr=3'],
  ['a list past the page', [{ pullRequestId: 9, sourceRefName: 'refs/heads/archive/z' }], true, 'cut short'],
]) {
  test(`run_findArchive_after_${what}_${cutShort ? 'exitsBadInput' : 'isTheWholeList'}`, t => {
    // Arrange
    const EXIT_OK = 0
    const EXIT_BAD_INPUT = 3
    const wantCode = cutShort ? EXIT_BAD_INPUT : EXIT_OK
    const after = join(tempDir(t), 'list.2.json')
    writeFileSync(after, JSON.stringify(past))

    // Act
    const { code, all } = findArchive([{ pullRequestId: 3, sourceRefName: 'refs/heads/archive/a' }], ['--after', after])

    // Assert
    assert.equal(code, wantCode, all().join('\n'))
    assert.ok(has(all(), /** @type {string} */ (wantText)), all().join('\n'))
  })
}

for (const more of [['--after'], ['--after', '-'], ['--after', '--page-size'], ['--bogus']]) {
  test(`run_findArchive_${more.join('_')}_exitsUsage`, () => {
    // Arrange
    const EXIT_USAGE = 2

    // Act
    const { code } = findArchive([], more)

    // Assert
    assert.equal(code, EXIT_USAGE)
  })
}

// Standard input that can't be read is bad input, named, never an empty list.
test('run_policiesStandardInputUnreadable_exitsBadInput', () => {
  // Arrange
  const EXIT_BAD_INPUT = 3
  const c = captured()
  c.io.stdin = () => { throw new Error('EAGAIN') }

  // Act
  const code = run(['policies', '-'], c.io)

  // Assert
  assert.equal(code, EXIT_BAD_INPUT)
  assert.ok(has(c.err, 'cannot read -: EAGAIN'), c.all().join('\n'))
})
