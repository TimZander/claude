// What craft-pr's image scripts share. Node rather than bash: Git Bash takes far longer to start
// each program on Windows.
import { spawnSync } from 'node:child_process'
import { dirname } from 'node:path'
import { fileURLToPath } from 'node:url'

const MAX_GIT_BYTES = 512 * 1024 * 1024
const HERE = dirname(fileURLToPath(import.meta.url))

/** Bad arguments; exits 2, where everything else exits 1. */
export class UsageError extends Error {}

/**
 * Runs git in this folder and returns its output, or undefined when it fails and `optional` is set.
 * git starts from this script's own folder: Windows looks for a program in the current one first,
 * and that is the repository.
 * @param {string} folder @param {string[]} args @param {{ optional?: boolean, input?: string }} [options]
 */
export function git(folder, args, { optional = false, input = '' } = {}) {
  const { status, stdout, stderr, error } = spawnSync('git', ['-C', folder, ...args], { cwd: HERE, input, maxBuffer: MAX_GIT_BYTES })
  if (error || status !== 0) {
    if (optional && !error) {
      return undefined
    }
    throw new Error(`git ${args[0]} failed: ${error?.message ?? stderr.toString().trim()}`)
  }
  return stdout
}

/** The bytes of a file in git as they would be on disk: --filters turns a Git LFS pointer into the image. @param {string} folder @param {string} id @param {string} path */
export const contents = (folder, id, path) => git(folder, ['cat-file', '--filters', `--path=${path}`, id])

/** A path to print: forward slashes, which every program on Windows takes too. @param {string} path */
export const shown = path => (process.platform === 'win32' ? path.replaceAll('\\', '/') : path).replace(/[\x00-\x1f\x7f]/g, '?')

/** Runs a script's work and turns what it throws into an exit code. @param {string} name @param {() => void} work */
export function run(name, work) {
  try {
    work()
  } catch (error) {
    console.error(`${name}: ${error instanceof Error ? error.message : error}`)
    process.exitCode = error instanceof UsageError ? 2 : 1
  }
}
