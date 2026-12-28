import { test, expect } from '@playwright/test'
import { createClient, type SupabaseClient } from '@supabase/supabase-js'

// Section 3, overnight order Dec 28 (Rizwan's own ask): a real bus
// status system -- in service / in workshop / retired -- one rule
// used everywhere (migration 1323), built on retire_vehicle/
// unretire_vehicle/swap_route_vehicle rather than a new status
// column -- vehicle_is_in_workshop() derives "in workshop" from the
// pre-existing vehicle_maintenance_orders table instead. Same
// direct-Supabase sign-in technique as the other security/retest spec
// files.

function requireEnv(name: string): string {
  const v = process.env[name]
  if (!v) throw new Error(`section3: ${name} is not set — run via "npm run test:roles".`)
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
    if (auErr || !authUser?.user?.email) throw new Error(`section3: could not resolve auth email for ${authUserId}: ${auErr?.message}`)
    const { data: link, error: linkErr } = await admin.auth.admin.generateLink({ type: 'magiclink', email: authUser.user.email })
    if (linkErr || !link?.properties?.hashed_token) throw new Error(`section3: generateLink failed for ${authUserId}: ${linkErr?.message}`)
    const plain = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    const { data: verified, error: verifyErr } = await plain.auth.verifyOtp({ token_hash: link.properties.hashed_token, type: 'magiclink' })
    if (verifyErr || !verified?.session) throw new Error(`section3: verifyOtp failed for ${authUserId}: ${verifyErr?.message}`)
    const client = createClient(SUPABASE_URL, ANON_KEY, { auth: { autoRefreshToken: false, persistSession: false } })
    await client.auth.setSession(verified.session)
    return client
  })()
  clientCache.set(authUserId, promise)
  return promise
}

async function clientForPortalUsername(username: string): Promise<SupabaseClient> {
  const { data: row, error } = await admin.from('portal_users').select('auth_user_id').ilike('username', username).maybeSingle()
  if (error || !row) throw new Error(`section3: portal_users "${username}" not found: ${error?.message}`)
  return clientForAuthUser(row.auth_user_id)
}

// All in the same QA fleet (0ad2186e-...), confirmed live.
const QA_BUS_03 = '328512ec-3c53-4c71-96f4-063ba9e36a3c' // 32 seats, real QA bookings -- never actually mutated by these tests
const QA_BUS_02 = '9a80087f-36ac-460f-8416-7421132cf833' // 32 seats, same fleet -- swap target/back
const QA_VERIFY_928 = '54f13103-3feb-45c6-8c51-a8031760bca4' // blocked, zero routes -- safe for a real status round-trip
const PK_ROUTE_RWP_KHI = '1004334c-33d6-4847-a7b7-4d884ee6d4de' // QA-BUS-03's real route
const OTHER_FLEET_VEHICLE = '66ea6aea-df09-42c3-8f49-84bb624051b2' // LEA-001, unrelated real fleet, active

test('section 3: retiring a bus with real future bookings requires a handling choice', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const { data: before } = await admin.from('vehicles').select('is_active, retired_at').eq('id', QA_BUS_03).single()

  const { error } = await owner.rpc('retire_vehicle', { p_vehicle_id: QA_BUS_03, p_reason: 'test' })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/upcoming booked seat/i)

  // Non-mutating: the exception fires before the function's own
  // UPDATE statement runs, so nothing should have changed.
  const { data: after } = await admin.from('vehicles').select('is_active, retired_at').eq('id', QA_BUS_03).single()
  expect(after).toEqual(before)
})

test('section 3: swap_route_vehicle refuses a replacement bus from a different fleet', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const { data: before } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()

  const { error } = await owner.rpc('swap_route_vehicle', { p_route_id: PK_ROUTE_RWP_KHI, p_new_vehicle_id: OTHER_FLEET_VEHICLE })
  expect(error).toBeTruthy()
  expect(error?.message).toMatch(/same fleet/i)

  const { data: after } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()
  expect(after?.vehicle_id).toBe(before?.vehicle_id)
})

test('section 3: swap bus for this trip -- real round trip on QA-BUS-03\'s own route, restored after', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const { data: before } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()
  expect(before?.vehicle_id, 'this test assumes the route starts on QA-BUS-03 -- re-run setup if it was left swapped').toBe(QA_BUS_03)

  const { error: swapErr } = await owner.rpc('swap_route_vehicle', { p_route_id: PK_ROUTE_RWP_KHI, p_new_vehicle_id: QA_BUS_02 })
  expect(swapErr).toBeFalsy()
  const { data: swapped } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()
  expect(swapped?.vehicle_id).toBe(QA_BUS_02)

  const { error: swapBackErr } = await owner.rpc('swap_route_vehicle', { p_route_id: PK_ROUTE_RWP_KHI, p_new_vehicle_id: QA_BUS_03 })
  expect(swapBackErr).toBeFalsy()
  const { data: restored } = await admin.from('vehicle_routes').select('vehicle_id').eq('id', PK_ROUTE_RWP_KHI).single()
  expect(restored?.vehicle_id).toBe(QA_BUS_03)
})

test('section 3: the one rule -- retiring forces is_active false, unretiring (no open workshop order) forces it back true', async () => {
  const owner = await clientForPortalUsername('qafleetowner2026')
  const { data: before } = await admin.from('vehicles').select('is_active, retired_at').eq('id', QA_VERIFY_928).single()
  expect(before?.is_active, 'QA-VERIFY-928 is expected blocked/retired going in').toBe(false)

  const { data: toService, error: e1 } = await owner.rpc('unretire_vehicle', { p_vehicle_id: QA_VERIFY_928 })
  expect(e1).toBeFalsy()
  expect((toService as { is_active: boolean }).is_active).toBe(true)
  const { data: midCheck } = await admin.from('vehicles').select('is_active, retired_at').eq('id', QA_VERIFY_928).single()
  expect(midCheck?.is_active).toBe(true)
  expect(midCheck?.retired_at).toBeNull()
  const { data: midStatus } = await admin.rpc('vehicle_service_status', { p_vehicle_id: QA_VERIFY_928 })
  expect(midStatus).toBe('in_service')

  const { data: toRetired, error: e2 } = await owner.rpc('retire_vehicle', {
    p_vehicle_id: QA_VERIFY_928, p_reason: 'test cleanup -- restoring original state',
  })
  expect(e2).toBeFalsy()
  expect((toRetired as { status: string }).status).toBe('retired')
  const { data: after } = await admin.from('vehicles').select('is_active, retired_at').eq('id', QA_VERIFY_928).single()
  expect(after?.is_active).toBe(false)
  expect(after?.retired_at).not.toBeNull()
  const { data: afterStatus } = await admin.rpc('vehicle_service_status', { p_vehicle_id: QA_VERIFY_928 })
  expect(afterStatus).toBe('retired')
})
