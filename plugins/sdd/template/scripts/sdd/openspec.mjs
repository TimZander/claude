// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// openspec.sh's second half: runs the OpenSpec CLI in this process, once the environment holds only
// what openspecEnv() lets it have.
//
//   node openspec.mjs <openspec.js> <openspec args...>
import { pathToFileURL } from 'node:url'
import { gitFromPathOnly, keepOpenspecEnv } from './sdd-archive.mjs'

gitFromPathOnly()
const [node, , bin, ...args] = process.argv
keepOpenspecEnv()
process.argv = [node, bin, ...args]
await import(pathToFileURL(bin).href)
