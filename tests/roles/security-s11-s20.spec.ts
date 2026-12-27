import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Dec 27 security review, batch 2, second half (S11-S20) -- plus a few
// of S5/S10's items deferred when batch 1 shipped. Same direct-Supabase
// sign-in technique as security-s1-s10.spec.ts (not a separate module to
// avoid pulling in Playwright's module resolution twice for near-
// identical code -- this file duplicates the small helper on purpose,
// matching that file's own precedent rather than introducing a shared
// lib on the first second file that needed it).

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-s11-s20: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`security-s11-s20: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-s11-s20: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-s11-s20: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-s11-s20: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// QA Peshawar-Karachi Coaches fixtures (real, long-standing QA fleet).
const PK_FLEET_ID = '0ad2186e-6cd6-4369-81f2-74bda2d30558'
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
const PK_VEHICLE_A = '328512ec-3c53-4c71-96f4-063ba9e36a3c'

test('S5: an accountant with no driving role cannot start a route run', async () => {
  const accountant = await clientForPortalUsername('qalahoreaccountant')
  const { error } = await accountant.rpc('start_route_run', { p_route_id: PK_ROUTE_RWP_KHI, p_direction: 'outbound' })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/can only start your own route/i)
})

test('S5: a terminal_staff member with no vehicle connection cannot record a fuel entry', async () => {
  const terminalStaff = await clientForPortalUsername('qastaffpeshawar')
  const { error } = await terminalStaff.rpc('record_fuel_entry', { p_vehicle_id: PK_VEHICLE_A, p_litres: 10, p_rate_pkr: 280 })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/do not manage this vehicle/i)
})

test('S10: terminal_staff at a non-origin counter cannot read the route departure chalan', async () => {
  // GT Road Terminal (qastaffpeshawar) is not this route's origin counter
  // (Faizabad Terminal, qastaffrawalpindi's) -- only the origin's own
  // staff, the operating driver, or owner/fleet_manager should see it.
  const wrongCounterStaff = await clientForPortalUsername('qastaffpeshawar')
  const { error } = await wrongCounterStaff.rpc('route_departure_chalan', { p_route_id: PK_ROUTE_RWP_KHI })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/do not manage this route/i)

  const rightCounterStaff = await clientForPortalUsername('qastaffrawalpindi')
  const { error: okErr } = await rightCounterStaff.rpc('route_departure_chalan', { p_route_id: PK_ROUTE_RWP_KHI })
  expect(okErr).toBeFalsy()
})

test('S12: a portal user cannot set their own verification/badge columns via a raw update', async () => {
  const { data: before } = await admin.from('portal_users').select('id, email_verified_at').ilike('username', 'qatestrider').single()
  if (!before) throw new Error('security-s11-s20: qatestrider portal_users row not found')

  const rider = await clientForPortalUsername('qatestrider')
  const { error } = await rider.from('portal_users')
    .update({ email_verified_at: new Date().toISOString(), cnic_verified: true })
    .eq('id', before.id)
    .select('id')
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/row-level security/i)

  // A column the policy doesn't protect (full_name) still writes fine --
  // proves this is real column scoping, not "riders can never update
  // their own row". Restores the original value, so this leaves no trace.
  const { data: nameBefore } = await admin.from('portal_users').select('full_name').eq('id', before.id).single()
  const { data: okWrite, error: okErr } = await rider.from('portal_users').update({ full_name: nameBefore!.full_name }).eq('id', before.id).select('id')
  expect(okErr).toBeFalsy()
  expect(okWrite ?? []).toHaveLength(1)
})

test('S14: redeeming a fleet-staff invite code meant for a different phone number is rejected', async () => {
  const code = '919191'
  const { data: inv, error: insErr } = await admin.from('fleet_staff_invites').insert({
    fleet_id: PK_FLEET_ID, invited_phone: '03001112233', role: 'driver', code,
    invited_by_portal_user_id: (await admin.from('portal_users').select('id').ilike('username', 'qafleetowner2026').single()).data!.id,
    expires_at: new Date(Date.now() + 60_000).toISOString(),
  }).select('id').single()
  expect(insErr).toBeFalsy()

  try {
    const rider = await clientForPortalUsername('qatestrider')
    const { error } = await rider.rpc('redeem_fleet_staff_invite', { p_code: code })
    expect(error).toBeTruthy()
    expect(error?.message).toMatch(/invalid or has expired/i)

    const { data: row } = await admin.from('fleet_staff_invites').select('redeemed_at').eq('id', inv!.id).single()
    expect(row?.redeemed_at).toBeNull()
  } finally {
    await admin.from('fleet_staff_invites').delete().eq('id', inv!.id)
  }
})

test('S16: a signed-in user with no booking or operating role on a route cannot join its live-tracking group', async () => {
  const accountant = await clientForPortalUsername('qalahoreaccountant')
  const { data: accountantPortalId } = await admin.from('portal_users').select('id').ilike('username', 'qalahoreaccountant').single()
  const { data, error } = await accountant.from('route_participants')
    .insert({ route_id: PK_ROUTE_RWP_KHI, portal_user_id: accountantPortalId!.id, is_active: true, sharing_location: true })
    .select('id')
  expect(error).toBeTruthy()
  expect(data ?? []).toHaveLength(0)
})

test('S17: a terminal_staff member with no connection to a vehicle cannot read its dashboard or owner contact details', async () => {
  const terminalStaff = await clientForPortalUsername('qastaffpeshawar')
  const { error } = await terminalStaff.rpc('vehicle_dashboard_summary', { p_vehicle_id: PK_VEHICLE_A })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/do not manage this vehicle/i)

  const { data: masked } = await terminalStaff.from('vehicles_masked').select('owner_mobile, bank_account_number').eq('id', PK_VEHICLE_A).maybeSingle()
  expect(masked?.owner_mobile ?? null).toBeNull()
  expect(masked?.bank_account_number ?? null).toBeNull()
})
