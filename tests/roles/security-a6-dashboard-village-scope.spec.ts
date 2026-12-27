import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 27 security retest, item A6: the admin dashboard's "Vehicles" stat
// tile (src/app/admin/(dashboard)/page.tsx) counted
// supabase.from('vehicles').select('id', { count: 'exact', head: true })
// with no tenant_id filter at all. vehicles' own base RLS SELECT policy
// ("vehicles_read_authenticated", migration 1106) is USING (true) —
// deliberately broad, because dozens of legitimate cross-village
// single-vehicle reads depend on it (migration 1213) — so that unscoped
// bulk count silently returned every village's vehicles, not just the
// signed-in admin's own. This is the same root-cause class as S2/S6/S10:
// a query that's fine for any *authenticated* role but was never scoped
// to *this admin's own village* for a bulk read.
//
// This isn't a browser/page test (that would need rendering the RSC
// page) -- it proves the fix at the same query-shape/RLS level the page
// itself now uses: .eq('tenant_id', <admin's own tenant>) on top of
// vehicles' already-broad base policy.
//
// Same sign-in pattern as security-s1-s10.spec.ts (generateLink +
// verifyOtp, no browser), reusing the same QA admin fixtures that file
// already established: qa-admin-village2@qa.dhabpari.local (tenant
// "QA Test Village", 0 real vehicles) and qa-admin-dhabpari@qa.dhabpari.local
// (tenant "Dhab Pari", the platform's one village with real fleet data).

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-a6: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

const clientCache = new Map<string, Promise<SupabaseClient>>()

async function clientForAuthUser(authUserId: string): Promise<SupabaseClient> {
  const cached = clientCache.get(authUserId)
  if (cached) return cached
  const promise = (async () => {
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(authUserId)
    if (auErr || !authUser?.user?.email) throw new Error(`security-a6: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-a6: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-a6: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForAdminEmail(email: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('admin_users').select('auth_user_id').ilike('email', email).maybeSingle()
  if (error || !row) throw new Error(`security-a6: admin_users "${email}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

test('A6: dashboard vehicle count scoped by tenant_id shows 0 for a village with no vehicles, not the platform-wide count', async () => {
  const { data: wrongTenant } = await admin.from('admin_users').select('tenant_id').ilike('email', 'qa-admin-village2@qa.dhabpari.local').single()
  expect(wrongTenant?.tenant_id).toBeTruthy()

  const wrongVillageAdmin = await clientForAdminEmail('qa-admin-village2@qa.dhabpari.local')

  // The exact query shape the dashboard tile now runs: scoped by this
  // admin's own tenant_id.
  const { count: scopedCount, error: scopedErr } = await wrongVillageAdmin
    .from('vehicles')
    .select('id', { count: 'exact', head: true })
    .eq('tenant_id', wrongTenant!.tenant_id)
  expect(scopedErr).toBeFalsy()
  expect(scopedCount).toBe(0)

  // Proves the bug this closes was real, not hypothetical: the exact
  // pre-fix query (same role, no tenant_id filter) still returns every
  // village's vehicles, because vehicles' base RLS SELECT policy is
  // deliberately left broad (migration 1213) -- the scoping has to come
  // from the app query, which is exactly what the dashboard fix adds.
  const { count: unscopedCount, error: unscopedErr } = await wrongVillageAdmin
    .from('vehicles')
    .select('id', { count: 'exact', head: true })
  expect(unscopedErr).toBeFalsy()
  expect(unscopedCount ?? 0).toBeGreaterThan(0)
  expect(unscopedCount).not.toBe(scopedCount)

  // Sanity check: this isn't "admins can never see vehicles" -- the
  // right village's own admin, scoped to their own tenant_id, still sees
  // their real count.
  const { data: rightTenant } = await admin.from('admin_users').select('tenant_id').ilike('email', 'qa-admin-dhabpari@qa.dhabpari.local').single()
  const rightVillageAdmin = await clientForAdminEmail('qa-admin-dhabpari@qa.dhabpari.local')
  const { count: rightScopedCount, error: rightErr } = await rightVillageAdmin
    .from('vehicles')
    .select('id', { count: 'exact', head: true })
    .eq('tenant_id', rightTenant!.tenant_id)
  expect(rightErr).toBeFalsy()
  expect(rightScopedCount ?? 0).toBeGreaterThan(0)
})
