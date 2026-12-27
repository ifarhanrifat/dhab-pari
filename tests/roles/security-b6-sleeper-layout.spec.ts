import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// B6, Dec 27 deep retest: "Seat map and preferences" -- QA-BUS-01 is a
// real 32-berth sleeper vehicle (is_sleeper=true in the DB), but
// RouteDetailPanel's own vehicle query never selected is_sleeper, so
// SeatPickerField's isSleeper prop was always undefined and the
// already-built berth layout (seatGrid.ts's sleeper_2x1) never
// rendered for any sleeper bus, on any route. This test exercises the
// exact query shape the fix now uses.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-b6-sleeper-layout: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-b6-sleeper-layout: portal_users "${username}" not found: ${error?.message}`)
  const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(row.auth_user_id)
  if (auErr || !authUser?.user?.email) throw new Error(`security-b6-sleeper-layout: could not resolve auth email: ${auErr?.message}`)
  const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
  if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-b6-sleeper-layout: generateLink failed: ${linkErr?.message}`)
  const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
  const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
  if (verifyErr || !verified?.session) throw new Error(`security-b6-sleeper-layout: verifyOtp failed: ${verifyErr?.message}`)
  const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
  await client.auth.setSession(verified.session)
  return client
}

test('B6: a rider reading a sleeper bus\'s own vehicle row sees is_sleeper=true, not silently dropped', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data: bus01, error } = await admin.from('vehicles').select('id').ilike('vehicle_number', 'QA-BUS-01').single()
  expect(error).toBeFalsy()
  // Exactly the query RouteDetailPanel now runs.
  const { data: v, error: vErr } = await rider.from('vehicles')
    .select('id, owner_name, vehicle_type, total_seats, commission_mode, category_id, vehicle_number, is_sleeper')
    .eq('id', bus01!.id).single()
  expect(vErr).toBeFalsy()
  expect(v?.is_sleeper).toBe(true)
  expect(v?.total_seats).toBe(32)
})
