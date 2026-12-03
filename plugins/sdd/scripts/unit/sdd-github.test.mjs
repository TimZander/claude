// sdd-github.mjs report: statuses and the comment, as package.json asks, against a fake fetch.
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { test } from 'node:test'
import { SCRIPTS, tempDir } from './helpers.mjs'

const { report } = await import(pathToFileURL(join(SCRIPTS, 'sdd-github.mjs')).href)

/**
 * Runs report against a fake GitHub: an existing comment by a person and one by the bot.
 * Returns the calls made (method, path, body) and the lines logged.
 * @param {{ after: (fn: () => void) => void }} t
 * @param {{ statuses: boolean, noComments?: boolean, refuse?: boolean, diff?: string }} options
 */
async function reportAgainstFake(t, { statuses, noComments = false, refuse = false, diff = 'success' }) {
  const HTTP_OK = 200
  const HTTP_FORBIDDEN = 403
  const comment = join(tempDir(t), 'comment.md')
  writeFileSync(comment, 'body\n')
  /** @type {string[]} */
  const calls = []
  const existing = [
    { id: 1, user: { login: 'someone' }, body: '<!-- sdd-main-spec-diff -->\nquoted by a person' },
    { id: 2, user: { login: 'github-actions[bot]' }, body: '<!-- sdd-main-spec-diff -->\nold' },
  ]
  const fetch = async (/** @type {string} */ url, /** @type {any} */ init) => {
    calls.push(`${init.method} ${new URL(url).pathname}${init.body ? ' ' + init.body : ''}`)
    const body = init.method === 'GET' ? JSON.stringify(noComments ? [] : existing) : '{}'
    return { ok: !(refuse && init.method === 'POST'), status: refuse ? HTTP_FORBIDDEN : HTTP_OK, text: async () => body }
  }
  /** @type {string[]} */
  const lines = []
  await report({
    env: { GITHUB_TOKEN: 't', GITHUB_REPOSITORY: 'o/r', PR_NUMBER: '7', HEAD_SHA: 'abc', RUN_URL: 'https://run' },
    fetch, log: (/** @type {string} */ x) => lines.push(x),
    config: { statuses, specDiffComment: true },
  }, new Map([['spec-checks', 'success'], ['archive-mechanical', 'not-an-archive-pr'], ['main-spec-diff', diff], ['requirements-through-change', '']]), comment)
  return { calls, lines }
}

test('report_statusesOff_editsOnlyItsOwnComment', async t => {
  // Act
  const { calls } = await reportAgainstFake(t, { statuses: false })

  // Assert
  assert.ok(!calls.some(x => x.startsWith('POST /repos/o/r/statuses')), 'posted statuses with statuses off')
  assert.ok(calls.includes('PATCH /repos/o/r/issues/comments/2 {"body":"body\\n"}'), calls.join('\n'))
  assert.ok(!calls.some(x => x.includes('comments/1')), "edited a person's comment")
})

test('report_statusesOn_postsAStatusPerCheck', async t => {
  // Act
  const { calls } = await reportAgainstFake(t, { statuses: true })

  // Assert
  assert.ok(calls.some(x => x.includes('"state":"success","context":"sdd/archive-mechanical","description":"Not an archive PR"')), calls.join('\n'))
  assert.ok(calls.some(x => x.includes('"state":"error","context":"sdd/requirements-through-change"')), "a check that didn't run is not error")
})

test('report_noActiveChangeAndNoComment_createsNone', async t => {
  // Act
  const { calls } = await reportAgainstFake(t, { statuses: false, noComments: true, diff: 'no-active-change' })

  // Assert
  assert.ok(!calls.some(x => x.startsWith('POST')), calls.join('\n'))
})

test('report_postRefused_reportsItAndDoesNotThrow', async t => {
  // Arrange
  const HTTP_FORBIDDEN = 403

  // Act
  const { lines } = await reportAgainstFake(t, { statuses: true, noComments: true, refuse: true })

  // Assert
  assert.ok(lines.some(x => x.includes(`could not post sdd/spec-checks (HTTP ${HTTP_FORBIDDEN})`)), lines.join('\n'))
})
