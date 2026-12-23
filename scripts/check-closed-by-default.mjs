// Job 7: lists every public-schema function callable by anon/PUBLIC —
// what an unauthenticated PostgREST request actually runs as — and
// fails the check if any of them aren't on the explicit allowlist.
// Read-only: runs one SELECT against the catalogs over the Supabase
// CLI's own linked-project connection (the same `supabase db query
// --linked` this whole session has used), no revokes, no writes.
//
// A function not on the allowlist isn't necessarily exploitable —
// most have their own internal authorization check (see the 1156/1127
// pattern: RAISE EXCEPTION if not admin/owner) — but relying on that
// alone, with no grant-level backstop, is exactly the gap 1127 found
// and fixed for one specific function. This is the project-wide check
// for the same class of gap; flagged functions need a human to read
// them and either add a reason to the allowlist or get revoked in
// their own migration — this script never revokes anything itself.

import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const dir = path.dirname(fileURLToPath(import.meta.url))
const sqlPath = path.join(dir, 'check-closed-by-default.sql')
const allowlistPath = path.join(dir, 'public-function-allowlist.json')

const output = execFileSync('supabase', ['db', 'query', '--linked', '-f', sqlPath], { encoding: 'utf8', maxBuffer: 1024 * 1024 * 32 })

const jsonStart = output.indexOf('{')
if (jsonStart === -1) {
  console.error('Could not find a JSON object in supabase db query output:\n' + output)
  process.exit(2)
}
let parsed
try {
  parsed = JSON.parse(output.slice(jsonStart))
} catch (err) {
  console.error('Failed to parse supabase db query output as JSON:', err.message)
  console.error(output)
  process.exit(2)
}

const rows = parsed.rows ?? []
const { allowed } = JSON.parse(readFileSync(allowlistPath, 'utf8'))

const flagged = rows.filter((r) => !(r.function_name in allowed))

console.log(`${rows.length} function(s) open to anon/PUBLIC; ${rows.length - flagged.length} allowlisted, ${flagged.length} flagged.\n`)

if (flagged.length > 0) {
  console.log('Flagged — not on the allowlist, needs review before any revoke migration:')
  for (const r of flagged) {
    console.log(`  ${r.signature}  open_to=${r.open_to}`)
  }
  process.exit(1)
}

console.log('All functions open to anon/PUBLIC are on the allowlist.')
