// Installed by the sdd plugin (sdd-init). Re-running sdd-init overwrites this file.
//
// openspec.sh's second half: runs the OpenSpec CLI in this process, once the environment holds only
// what openspecEnv() lets it have.
//
//   node openspec.mjs <openspec.js> <openspec args...>
import { pathToFileURL } from 'node:url'
import { gitFromPathOnly, openspecEnv } from './sdd-archive.mjs'

gitFromPathOnly()
const [node, , bin, ...args] = process.argv
const env = openspecEnv()
for (const name of Object.keys(process.env)) {
  delete process.env[name]
}
Object.assign(process.env, env)
process.argv = [node, bin, ...args]
await import(pathToFileURL(bin).href)
