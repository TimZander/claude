// Shared by the sdd plugin's unit tests (node --test): where the scripts under test live, a
// captured io for their run() functions, and throwaway directories.
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

/** template/scripts/sdd/: the scripts sdd-init copies into a repository. */
export const SCRIPTS = join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'template', 'scripts', 'sdd')

/**
 * An io for a script's run(): standard input as given, output and errors kept as lines.
 * @param {string} [stdin]
 * @param {{ cwd?: string, root?: string }} [where]
 */
export function captured(stdin = '', where = {}) {
  /** @type {string[]} */
  const out = []
  /** @type {string[]} */
  const err = []
  return {
    io: { out: (/** @type {string} */ x) => out.push(...String(x).split('\n')), err: (/** @type {string} */ x) => err.push(...String(x).split('\n')), stdin: () => stdin, ...where },
    out,
    err,
    /** Every line, output then errors, as `expect_exit` in test_sdd.sh kept them. */
    all: () => [...out, ...err],
  }
}

/**
 * A directory removed when the test ends.
 * @param {{ after: (fn: () => void) => void }} t the test context
 */
export function tempDir(t) {
  const dir = mkdtempSync(join(tmpdir(), 'sdd-unit-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

/**
 * A checkout root whose package.json holds the `sdd` settings given (none: no `sdd` key).
 * @param {{ after: (fn: () => void) => void }} t
 * @param {unknown} [sdd]
 */
export function rootWith(t, sdd) {
  const dir = tempDir(t)
  writeFileSync(join(dir, 'package.json'), JSON.stringify(sdd === undefined ? {} : { sdd }))
  return dir
}
