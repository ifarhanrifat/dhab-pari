import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'
import { createHash } from 'crypto'

// Dec 27 security review, batch 1 (S1-S10) -- each test proves a real
// attack confirmed live against the pre-fix schema now fails. Signs in
// directly against Supabase (no browser needed) using the same
// generateLink+verifyOtp pattern as tests/roles/lib/qaSignIn.ts, keyed
// by portal username or admin email rather than going through a page.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`security-s1-s10: ${name} is not set — run via "npm run test:roles".`)
  return v
}

const SUPABASE_URL = requireEnv('NEXT_PUBLIC_SUPABASE_URL')
const ANON_KEY = requireEnv('NEXT_PUBLIC_SUPABASE_ANON_KEY')
const SERVICE_ROLE_KEY = requireEnv('SUPABASE_SERVICE_ROLE_KEY')

const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } })

// The rest of the role suite already signs in as these same QA
// identities via generateLink+verifyOtp -- Supabase Auth rate-limits
// that endpoint, and running this file's own fresh sign-in per test on
// top pushed the combined suite over it (confirmed live: unrelated
// files' sign-ins started failing too, not just this file's). Cache one
// client per identity for the life of the test run instead of
// re-authenticating every time the same account is needed again.
const clientCache = new Map<string, Promise<SupabaseClient>>()

async function clientForAuthUser(authUserId: string): Promise<SupabaseClient> {
  const cached = clientCache.get(authUserId)
  if (cached) return cached
  const promise = (async () => {
    const { data: authUser, error: auErr } = await admin.auth.admin.getUserById(authUserId)
    if (auErr || !authUser?.user?.email) throw new Error(`security-s1-s10: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`security-s1-s10: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`security-s1-s10: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`security-s1-s10: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

async function clientForAdminEmail(email: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('admin_users').select('auth_user_id').ilike('email', email).maybeSingle()
  if (error || !row) throw new Error(`security-s1-s10: admin_users "${email}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// QA Peshawar-Karachi Coaches fixtures (real, long-standing QA fleet).
const PK_FLEET_ID = '0ad2186e-6cd6-4369-81f2-74bda2d30558'
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de'
const PK_VEHICLE_A = '328512ec-3c53-4c71-96f4-063ba9e36a3c'
const PK_VEHICLE_B = '54bb53f4-8de0-4c88-a8fd-7beb233a62dd'

test('S1: a rider with no fleet relationship cannot assign a route substitute', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { error } = await rider.rpc('assign_route_substitute', {
    p_route_id: PK_ROUTE_RWP_KHI,
    p_substitute_vehicle_id: PK_VEHICLE_B,
    p_reason: 'security test — must be rejected',
  })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/do not manage this route/i)
})

test('S2: an admin of a different village cannot update another village\'s fleet', async () => {
  const { data: before } = await admin.from('fleets').select('logo_url').eq('id', PK_FLEET_ID).single()

  const wrongVillageAdmin = await clientForAdminEmail('qa-admin-village2@qa.dhabpari.local')
  const { data, error } = await wrongVillageAdmin.from('fleets').update({ logo_url: 'security-test-should-not-apply' }).eq('id', PK_FLEET_ID).select('id')
  expect(error).toBeFalsy()
  expect(data ?? []).toHaveLength(0)

  // Sanity check: the fleet's own village admin still can (proves this
  // is real village scoping, not "admins can never touch fleets") --
  // writes back its own existing value, so this leaves no trace.
  const rightVillageAdmin = await clientForAdminEmail('qa-admin-dhabpari@qa.dhabpari.local')
  const { data: ok, error: okErr } = await rightVillageAdmin.from('fleets').update({ logo_url: before?.logo_url ?? null }).eq('id', PK_FLEET_ID).select('id')
  expect(okErr).toBeFalsy()
  expect(ok ?? []).toHaveLength(1)
})

test('S2: bank/owner columns on fleets are not writable by raw update at all', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const { error } = await owner.from('fleets').update({ jazzcash_number: '03000000000' }).eq('id', PK_FLEET_ID)
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/set_fleet_payment_info|permission denied|column/i)
})

test('S5: a driver cannot set refund tiers or fare policy on their own route', async () => {
  const driver = await clientForPortalUsername('qadrivercoaster3')
  const { error: tiersErr } = await driver.rpc('set_route_refund_tiers', {
    p_route_id: PK_ROUTE_RWP_KHI,
    p_tiers: [{ min_hours_before_departure: 0, refund_pct: 100 }],
  })
  expect(tiersErr).toBeTruthy()
  expect(tiersErr?.message).toMatch(/can only manage your own route/i)

  const terminalStaff = await clientForPortalUsername('qastaffpeshawar')
  const { error: fareErr } = await terminalStaff.rpc('set_route_fare_policy', {
    p_route_id: PK_ROUTE_RWP_KHI,
    p_fare_per_km_min_pkr: 5,
    p_fare_per_km_max_pkr: 10,
  })
  expect(fareErr).toBeTruthy()
  expect(fareErr?.message).toMatch(/can only manage your own route/i)
})

test('S6: an admin of a different village cannot read fleet payment info or fleet staff', async () => {
  const wrongVillageAdmin = await clientForAdminEmail('qa-admin-village2@qa.dhabpari.local')
  const { error } = await wrongVillageAdmin.rpc('fleet_payment_info', { p_fleet_id: PK_FLEET_ID })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/do not have payment-details access/i)

  const { data: staffRows, error: staffErr } = await wrongVillageAdmin.from('fleet_staff').select('id').eq('fleet_id', PK_FLEET_ID)
  expect(staffErr).toBeFalsy()
  expect(staffRows ?? []).toHaveLength(0)

  // Right-village admin still gets through.
  const rightVillageAdmin = await clientForAdminEmail('qa-admin-dhabpari@qa.dhabpari.local')
  const { error: okErr } = await rightVillageAdmin.rpc('fleet_payment_info', { p_fleet_id: PK_FLEET_ID })
  expect(okErr).toBeFalsy()
})

test('S7: a driver cannot record a vehicle cash remittance on their own vehicle', async () => {
  const driver = await clientForPortalUsername('qadrivercoaster3')
  const { error } = await driver.rpc('record_vehicle_cash_remittance', {
    p_vehicle_id: PK_VEHICLE_A,
    p_amount_pkr: 500,
    p_note: 'security test — must be rejected',
  })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/owner, fleet manager or accountant/i)
})

test('S3: an unrelated signed-in rider cannot download another applicant\'s vehicle-registration document', async () => {
  const rider = await clientForPortalUsername('qatestrider')
  const { data, error } = await rider.storage.from('vehicle_registration_documents').download('1794298872196_75519.png')
  expect(data).toBeFalsy()
  expect(error).toBeTruthy()
})

test('S4: a password-reset code locks out after 5 wrong attempts, even the real code', async () => {
  const QA_ADMIN_ID = '2df768d9-f9c0-4c92-a5fc-9eac75f39299' // qa-admin-dhabpari@qa.dhabpari.local
  const realCode = '482913'
  const codeHash = createHash('sha256').update(realCode).digest('hex')

  await admin.from('verification_codes').delete().eq('purpose', 'password_reset').eq('account_id', QA_ADMIN_ID)
  await admin.from('verification_codes').insert({
    purpose: 'password_reset', account_type: 'admin_user', account_id: QA_ADMIN_ID,
    code_hash: codeHash, expires_at: new Date(Date.now() + 15 * 60_000).toISOString(),
  })

  try {
    let lastBody: { error?: string } = {}
    for (let i = 0; i < 5; i++) {
      const res = await fetch('https://www.dhabpari.com/api/admin/reset-password-with-code', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: 'qa-admin-dhabpari@qa.dhabpari.local', code: '000000', newPassword: 'Wont-Matter-1!' }),
      })
      lastBody = await res.json()
      expect(lastBody.error).toMatch(/wrong or has expired/i)
    }

    const { data: row } = await admin.from('verification_codes').select('attempts').eq('purpose', 'password_reset').eq('account_id', QA_ADMIN_ID).single()
    expect(row?.attempts).toBe(5)

    // Even the real code is rejected once the attempt cap is hit.
    const res = await fetch('https://www.dhabpari.com/api/admin/reset-password-with-code', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'qa-admin-dhabpari@qa.dhabpari.local', code: realCode, newPassword: 'Wont-Matter-1!' }),
    })
    const body = await res.json()
    expect(body.error).toMatch(/wrong or has expired/i)
  } finally {
    await admin.from('verification_codes').delete().eq('purpose', 'password_reset').eq('account_id', QA_ADMIN_ID)
  }
})

test('S8/S9: a terminal_staff member cannot cancel or board a ticket sold at a different counter', async () => {
  const OTHER_COUNTER_ID = '6e854cd7-f8d1-4a68-b66b-af1a35cc84bf' // Faisalabad General Bus Stand, same fleet as qastaffpeshawar's GT Road Terminal
  const { data: recorder } = await admin.from('portal_users').select('id').ilike('username', 'qastaffpeshawar').single()
  const { data: booking, error: insertErr } = await admin.from('manual_ride_bookings').insert({
    route_id: PK_ROUTE_RWP_KHI, counter_id: OTHER_COUNTER_ID, travel_date: '2027-06-15', seats: 1,
    passenger_name: 'S8/S9 security test', total_amount_pkr: 100, payment_method: 'cash', status: 'confirmed',
    ticket_no: 'DP-S8S9TEST', recorded_by_portal_user_id: recorder!.id,
  }).select('id').single()
  expect(insertErr).toBeFalsy()

  try {
    const staffAtOtherCounter = await clientForPortalUsername('qastaffpeshawar')

    const { error: boardErr } = await staffAtOtherCounter.rpc('board_manual_ticket', { p_id: booking!.id })
    expect(boardErr).toBeTruthy()
    expect(boardErr?.message).toMatch(/your own terminal/i)

    const { error: cancelErr } = await staffAtOtherCounter.rpc('cancel_manual_booking', { p_id: booking!.id, p_reason: 'security test' })
    expect(cancelErr).toBeTruthy()
    expect(cancelErr?.message).toMatch(/your own counter/i)
  } finally {
    await admin.from('manual_ride_bookings').delete().eq('id', booking!.id)
  }
})
